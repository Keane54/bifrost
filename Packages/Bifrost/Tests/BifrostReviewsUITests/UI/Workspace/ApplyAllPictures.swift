// With BIFROST_PICTURES=1 these save the sheet of Apply all, in each of its states, to
// .build/pictures/apply-all, for a person to look at beside the design.
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

@MainActor
@Suite(
    .serialized, .enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
final class ApplyAllPictures: AgentCardsFixture {
    // One comment, and what the agent has made of it.
    private struct Item {
        var author: String
        var path: String
        var line: Int?
        var said: String
        var why: String
        var ask: Ask
        var code = ""
        var agent: String?
    }

    private static func ago(_ minutes: Double) -> Date {
        Workspace.now.addingTimeInterval(-60 * minutes)
    }

    // MARK: - What's ready

    private static let points = """
        diff --git a/src/checkout/CollectionPoints.tsx b/src/checkout/CollectionPoints.tsx
        --- a/src/checkout/CollectionPoints.tsx
        +++ b/src/checkout/CollectionPoints.tsx
        @@ -19,6 +19,9 @@ export function CollectionPoints({ postcode, saved }: Props) {
           const points = usePoints(postcode);
        -  const last = points.find((p) => p.id === saved).id;
        +  const last = points.find((p) => p.id === saved)?.id;
        +  if (points.length === 0) {
        +    return <NoPoints postcode={postcode} />;
        +  }
           const choose = (point: Point) => {
             account.save(remembered, point.id);
             onChoose(point);
           };

        """

    private static let reply = Item(
        author: "payments-dev", path: "src/checkout/CollectionPoints.tsx", line: 16,
        said: "What happens on a shared computer? The next person sees where the last one "
            + "collects their orders.",
        why: "It's kept per account on purpose, so the code stays as it is.",
        ask: .reply(
            "It's kept per account on purpose: the ticket asks for the same point on the next "
                + "order from any browser.\n\nOn a shared computer the next person signs in to "
                + "their own account, so they never see this one."),
        code: """
            @@ -13,4 +13,6 @@ export function CollectionPoints({ postcode, saved }: Props) {
               const account = useAccount();
            +  const choose = (point: Point) => {
            +    account.save(remembered, point.id);
            """)

    private static let ticket = Item(
        author: "delivery-web-dev", path: "src/checkout/CollectionPoints.tsx", line: 16,
        said: "How long do we keep it? The ticket doesn't say.",
        why: "The ticket doesn't say how long the point is kept.",
        ask: .ticket(
            TicketEdit(
                key: "SHOP-377", field: .criteria, change: "say how long it's kept",
                reply: "For a year. I've added that to the ticket.",
                texts: TicketTexts(
                    current: "- A customer can choose a collection point.\n"
                        + "- The last one is there again for the next order.",
                    new: "- A customer can choose a collection point.\n"
                        + "- The last one is there again for the next order, for a year."))))

    private static let order = Item(
        author: "delivery-web-dev", path: "src/checkout/usePoints.ts", line: 8,
        said: "Is this list in any order?", why: "The API sorts the list already.",
        ask: .reply("Yes, nearest first. The API sorts it by distance from the postcode."),
        code: """
            @@ -6,3 +6,4 @@
            +export function usePoints(postcode: string) {
            +  return useQuery(["points", postcode], () => api.points(postcode));
            """)

    private static let choice = Item(
        author: "payments-dev", path: "src/checkout/NoPoints.tsx", line: 4,
        said: "Should this offer home delivery?",
        why: "Both are easy to make, and the ticket says nothing about it.",
        ask: .choices([
            Choice(label: "Offer home delivery", suggested: true),
            Choice(label: "Only say there's none", suggested: false),
        ]))

    private static func change(_ letter: String, files: Int = 1) throws -> HeldChange {
        HeldChange(
            owner: try #require(NodeID("T_3")), commit: try commit(letter), base: try commit("a"),
            message: "fix(checkout): say when there's no collection point nearby",
            paths: ["src/checkout/CollectionPoints.tsx"],
            stat: DiffStat(files: files, added: 4, removed: 1))
    }

    private static func commit(_ letter: String) throws -> CommitID {
        try #require(CommitID(String(repeating: letter, count: 40)))
    }

    private static func fix() throws -> Item {
        Item(
            author: "payments-dev", path: "src/checkout/CollectionPoints.tsx", line: 21,
            said: "This breaks when there's no collection point near the postcode.",
            why: "find() returned undefined for a postcode with no points, and the list crashed.",
            ask: .change(try change("1")))
    }

    // MARK: - The window and the sheet

    private func make(_ items: [Item]) async throws -> (ReviewWindow, ApplyAllModel) {
        let queue = try PictureQueue.make()
        pr = try #require(queue.rows.first { $0.id.number == 919 }).id
        workspace.source.list.account = "user-a"
        workspace.source.list.queue = queue
        workspace.links.sendsFixes = true
        workspace.links.submission = { _, _, _ in nil }
        workspace.head.read.headRef = "collection-points"
        workspace.talk.key = pr
        workspace.talk.decisions = [
            .init(
                login: "payments-dev", userID: try node("U_1"), isBot: false,
                state: .changesRequested)
        ]
        workspace.talk.threads = try items.enumerated().map { at, item in
            FullThread(
                thread: PRThread(
                    id: try node("T_\(at + 1)"), resolved: false, path: item.path, line: item.line,
                    comments: [
                        PRComment(
                            id: try node("C_\(at + 1)"), databaseID: at + 1,
                            author: Author(
                                login: item.author, isBot: false, association: .member),
                            body: item.said, createdAt: Self.ago(200 - Double(at)))
                    ]), isOutdated: false, diffHunk: item.code, viewerCanReply: true,
                viewerCanResolve: true)
        }
        board = BoardFacts(name: "Board-A") { _ in true }
        patches[try Self.commit("1")] = .text(Self.points)
        patches[try Self.commit("2")] = .text(Self.large)
        for (at, item) in items.enumerated() {
            var question = Question(
                text: item.said, ask: item.ask, line: item.why,
                place: "\(item.path) line \(item.line ?? 1)", author: item.author, body: item.said,
                kind: .thread, at: Self.ago(100 - Double(at)), seenUntil: Self.ago(100))
            question.agentReply = item.agent
            await store.update { [pr, id = try node("T_\(at + 1)"), question] state in
                state.prs[pr, default: PRState()].questions[id] = question
            }
        }
        let count = { (matches: (Ask) -> Bool) in items.count { matches($0.ask) } }
        let replies = count { if case .reply = $0 { true } else { false } }
        let tickets = count { if case .ticket = $0 { true } else { false } }
        let choices = count { if case .choices = $0 { true } else { false } }
        workspace.source.agent = AgentFacts(
            row: try AgentWorkTests.row(
                .mine(.comments, .proposals(proposals: items.count, questions: 0)), id: pr
            ) { ($0.replies, $0.ticketEdits, $0.choices) = (replies, tickets, choices) })
        let review = workspace.window()
        await load()
        let flow = try #require(page.proposals.flow)
        await flow.loadPatches()
        // The page may have been reading them already.
        await waitUntil {
            items.allSatisfy { item in
                if case .change(let change) = item.ask { flow.patches[change.commit] != nil }
                else { true }
            }
        }
        page.run(.applyAll)
        return (review, try #require(review.applyAll))
    }

    private func save(
        _ review: ReviewWindow, _ model: ApplyAllModel, _ name: String, width: CGFloat = 1280,
        height: CGFloat = 800
    ) async throws {
        review.window.setContentSize(NSSize(width: width, height: height))
        await review.settle { review.split.content.section == self.page.section }
        review.window.layoutIfNeeded()
        let back = try #require(Snapshot.image(of: review.split.view, background: .black))
        let image = try await SheetPicture.image(
            of: ApplyAllSheet(model: model, page: page) { _ in }, over: back, width: width
        ) {
            let row = model.rows.first { $0.id == model.selected }
            guard case .change(let change)? = row?.card.ask else { return }
            await waitUntil { model.patches[change.commit] != nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try write(image, name)
    }

    private func write(_ image: CGImage, _ name: String) throws {
        let folder = try Repo.root().appending(path: ".build/pictures/apply-all")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "\(name).png"))
    }

    private func select(_ number: Int, _ model: ApplyAllModel) throws {
        model.select(.item(try node("T_\(number)")))
    }

    private func close(_ review: ReviewWindow) async {
        review.endSheet()
        review.window.close()
        await end()
    }

    // MARK: - The pictures

    @Test func fiveItems() async throws {
        let (review, model) = try await make([
            Self.reply, Self.ticket, try Self.fix(), Self.order, Self.choice,
        ])
        review.window.setContentSize(NSSize(width: 1280, height: 800))
        review.window.layoutIfNeeded()
        try write(
            try #require(Snapshot.image(of: review.split.view, background: .black)), "strip")
        try await save(review, model, "5-items")
        try select(2, model)
        try await save(review, model, "5-items-ticket")
        try select(3, model)
        try await save(review, model, "5-items-fix")
        try await save(review, model, "narrow", width: 900, height: 640)
        try select(5, model)
        try await save(review, model, "5-items-question")
        for row in model.rows { if row.isTicked { model.toggle(row) } }
        try await save(review, model, "none-ticked")
        await close(review)
    }

    // The others were dealt with somewhere else while it was open.
    @Test func oneItem() async throws {
        let (review, model) = try await make([Self.reply, Self.order])
        await store.update { [pr, id = try node("T_2")] in $0.prs[pr]?.questions[id] = nil }
        try await save(review, model, "1-item")
        await close(review)
    }

    @Test func fourteenItems() async throws {
        var items = [Self.reply, Self.ticket, try Self.fix(), Self.order]
        for number in 5...13 {
            var item = Self.order
            item.author = number.isMultiple(of: 2) ? "tax-rules-dev" : "refunds-developer"
            item.line = 10 + number * 7
            items.append(item)
        }
        items.append(Self.choice)
        let (review, model) = try await make(items)
        try await save(review, model, "14-items")
        await close(review)
    }

    @Test func aLongReplyAndALargeDiff() async throws {
        var long = Self.reply
        let part =
            "It's kept per account on purpose: the ticket asks for the same point on the next "
            + "order from any browser. On a shared computer the next person signs in to their own "
            + "account, so they never see this one."
        long.ask = .reply(
            (1...7).map { "\($0). \(part)" }.joined(separator: "\n") + "\n\n```ts\n"
                + "account.save(remembered, point.id);\n```\n\n" + part)
        var large = try Self.fix()
        large.ask = .change(try Self.change("2", files: 3))
        let (review, model) = try await make([long, Self.order, large])
        try await save(review, model, "long-reply")
        try select(3, model)
        try await save(review, model, "large-diff")
        await close(review)
    }

    @Test func howItGoes() async throws {
        let (review, model) = try await make([
            Self.reply, Self.ticket, try Self.fix(), Self.order,
        ])
        ends = [
            try node("T_1"): .done(pushed: nil),
            try node("T_2"): .ticketFailed,
            try node("T_3"): .done(pushed: try Self.commit("1")),
            try node("T_4"): .done(pushed: nil),
        ]
        holdsApply = true
        model.apply(click: UserClick())
        gate.open()
        await waitUntil { model.rows.first?.state.isApplied == true }
        try select(2, model)
        try await save(review, model, "applying")
        gate.openAll()
        await model.applying?.value
        try await save(review, model, "failure")
        await close(review)
    }

    @Test func aStopHalfwayAndAChange() async throws {
        let (review, model) = try await make([
            Self.reply, Self.ticket, try Self.fix(), Self.order,
        ])
        await store.update { [pr, first = try node("T_1"), last = try node("T_4")] in
            $0.prs[pr]?.questions[first]?.ask = .reply("It's kept per account on purpose.")
            $0.prs[pr]?.questions[last] = nil
        }
        try await save(review, model, "changed")
        await close(review)
    }

    @Test func yourOwnWords() async throws {
        let (review, model) = try await make([Self.reply, Self.ticket, Self.order])
        let card = { try #require(model.rows.first { $0.id == model.selected }).card }
        model.edit(try card())
        model.type(
            reply: "It's per account on purpose, as the ticket asks for the same point from any "
                + "browser.", try card())
        try await save(review, model, "edit-open")
        model.save(try card())
        await model.saving?.value
        try await save(review, model, "edited")
        review.endSheet()
        page.show(card: try card().id)
        await review.settle { self.page.wanted == nil }
        // It scrolls there once the page has opened the place it's in.
        for _ in 1...10 {
            try await Task.sleep(for: .milliseconds(50))
            review.window.layoutIfNeeded()
        }
        try write(
            try #require(Snapshot.image(of: review.split.view, background: .black)),
            "view-edited")
        await close(review)
    }

    @Test func talkingToTheAgent() async throws {
        let (review, model) = try await make([Self.reply, Self.ticket, Self.order])
        let card = { try #require(model.rows.first { $0.id == model.selected }).card }
        let turns = [
            (
                "Is it cleared when somebody signs out?",
                "Yes. account.save writes to the account and not to the browser, and signing out "
                    + "clears what's on screen. CollectionPoints.test.tsx has a test for it.",
                "It's kept per account on purpose. Signing out clears it from the screen."
            ),
            (
                "Say why in one sentence, please.", "It's one sentence now.",
                "It's per account on purpose, as the ticket asks for the same point from any "
                    + "browser."
            ),
        ]
        for (at, turn) in turns.enumerated() {
            model.type(notes: turn.0, try card())
            if at == 0 { try await save(review, model, "talk-typed") }
            model.send(try card())
            await model.saving?.value
            if at == 0 { try await save(review, model, "talk-working") }
            await store.update { [pr, id = try node("T_1")] state in
                guard var question = state.prs[pr]?.questions[id] else { return }
                (question.answer, question.line) = (nil, turn.1)
                question.ask = .reply(turn.2)
                question.at = Self.ago(50 - Double(at))
                state.prs[pr]?.questions[id] = question
                state.queue = []
            }
        }
        try await save(review, model, "talk-two-answers")
        await close(review)
    }

    // Three files, one long, one moved and one that's gone.
    private static var large: String {
        let long = (1...220).map { line in
            line.isMultiple(of: 3)
                ? "+  const point\(line) = points[\(line)] ?? nearest(postcode);"
                : "   // The point of row \(line), as the list has it."
        }
        let added = long.count { $0.hasPrefix("+") }
        return ([
            "diff --git a/src/checkout/CollectionPoints.tsx b/src/checkout/CollectionPoints.tsx",
            "--- a/src/checkout/CollectionPoints.tsx", "+++ b/src/checkout/CollectionPoints.tsx",
            "@@ -1,\(long.count - added) +1,\(long.count) @@",
        ] + long + [
            "diff --git a/src/points.ts b/src/checkout/points.ts", "similarity index 100%",
            "rename from src/points.ts", "rename to src/checkout/points.ts",
            "diff --git a/src/old.ts b/src/old.ts", "deleted file mode 100644",
            "--- a/src/old.ts", "+++ /dev/null", "@@ -1,2 +0,0 @@", "-export const old = 1;",
            "-export const older = 2;",
        ]).joined(separator: "\n") + "\n"
    }
}
