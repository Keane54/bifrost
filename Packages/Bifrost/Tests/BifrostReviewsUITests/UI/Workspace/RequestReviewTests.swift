// Request review from the window: where it's offered, why it isn't, and the sheet behind it. The
// GitHub here is made up, so nobody's ever asked.
import AppKit
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI
@testable import BifrostWindows

@MainActor
@Suite("Request review", .testTimeLimit)
struct RequestReviewTests {
    private let folder: TemporaryFolder
    private let store: ReviewsStore
    private let workspace: Workspace
    private let github = FakeGitHub()
    private let work: Fixes
    private let submitter: Submitter
    private let pr: PRKey
    private var page: ReviewPage { workspace.page }

    // One of your own that user-b wants something changed in. They looked at an earlier commit, and
    // nothing of what they said is open.
    init() async throws {
        folder = try TemporaryFolder()
        store = try await ReviewsStore.open(
            layout: ReviewsLayout(
                folder: URL(filePath: folder.realPath + "/reviews", directoryHint: .isDirectory)),
            log: Recorder<StoreEvent>())
        workspace = try Workspace()
        pr = try Workspace.key(1)
        let now = try Workspace.facts(pr)
        work = Fixes(
            made: MadeFixes(
                draft: [],
                push: SentPush(
                    from: now.head, to: now.tip, fixes: [], message: "", paths: [],
                    isSigned: false), mayHold: nil))
        submitter = Submitter(
            sends: true, sendsFixes: true, files: store.files,
            github: GitHubClient(access: github),
            writes: ReviewWrites(files: store.files, clock: ManualClock()), turns: PRTurns(),
            pause: {})
        submitter.fixes = work
        workspace.source.list.queue = PRQueue([
            PRQueueRow(
                id: pr, group: .needsAttention, title: "Change 1", author: "viewer-a",
                isYours: true,
                reason: PRReason(
                    "Changes requested", at: Workspace.now, step: .fix, about: .changes))
        ])
        workspace.source.list.account = "viewer-a"
        workspace.head.read.author = "viewer-a"
        workspace.talk.author = "viewer-a"
        workspace.talk.decisions = [decision("user-b")]
        workspace.talk.reviews = [try review("user-b", of: "c")]
    }

    private func end() async {
        await store.close().value
        folder.remove()
    }

    private func decision(_ login: String) -> FullPR.Decision {
        .init(
            login: login, userID: NodeID("ID-\(login)"), isBot: false, state: .changesRequested)
    }

    private func review(_ login: String, of digit: String) throws -> PRReview {
        PRReview(
            id: try #require(NodeID("R-\(login)")), databaseID: 1,
            author: Author(login: login, isBot: false, association: .member),
            state: .changesRequested, body: "Please split it.", submittedAt: Workspace.now,
            commit: String(repeating: digit, count: 40), url: nil)
    }

    private func submits() {
        workspace.links.saved = { [store] in store.files[$0] }
        workspace.links.type = { [store] in store.files.type($0, $1) }
        workspace.links.submission = { [store, submitter] in
            SubmitModel(pr: $0, facts: $1, look: $2, submitter: submitter, files: store.files)
        }
        workspace.links.sendsFixes = true
        workspace.links.askedAlready = { [work] in work.askedAlready(for: $1, on: $0) }
    }

    private var goal: OverviewPoint.Goal? {
        page.points.first { $0.id == "changes-user-b" }?.goal
    }

    // MARK: - Where it's offered

    @Test func theMenuSaysWhyNobodyCanBeAsked() async throws {
        let review = workspace.window()
        defer { review.window.close() }
        func says(
            _ why: String?, sourceLocation: SourceLocation = #_sourceLocation
        ) {
            expectEqual(
                review.menuState.title(.requestReview),
                why.map { "Request Review (\($0))" } ?? "Request Review\u{2026}",
                sourceLocation: sourceLocation)
            #expect(
                review.menuState.can(.requestReview) == (why == nil),
                sourceLocation: sourceLocation)
        }
        // The next look at GitHub, with something else about it.
        func with(_ why: String?, _ change: () throws -> Void) async throws {
            let (talk, head) = (workspace.talk, workspace.head)
            try change()
            await workspace.poll()
            says(why)
            (workspace.talk, workspace.head) = (talk, head)
        }
        says("off in this version")
        submits()
        says("not loaded")
        workspace.source.list.account = nil
        says("waiting for your GitHub account")
        workspace.source.list.account = "viewer-a"
        // The trial build has the sheet, but it asks nobody.
        workspace.links.sendsFixes = false
        says("off in this version")
        workspace.links.sendsFixes = true

        try await with(nil) {}
        try await with("not loaded") { workspace.talk.truncated = true }
        try await with("not open") { workspace.talk.state = .closed }
        try await with("not your pull request") { workspace.talk.author = "user-a" }
        try await with("a draft") { workspace.head.status = .draft }
        try await with("nobody to ask") { workspace.talk.requested = ["user-b"] }
        try await with("nobody to ask") { workspace.talk.decisions[0].state = .approved }
        try await with("nobody to ask") {
            work.asked = [workspace.talk.headSHA: ["user-b"]]
        }
        work.asked = [:]
        try await with(nil) {}
        // The page is behind the table, so you couldn't see what you'd ask about.
        try review.press("0")
        #expect(page.showsTable && !review.menuState.can(.requestReview))
        // It writes to somebody, so no key gets there.
        let command = ReviewCommand.requestReview
        #expect(command.key == nil && command.chord == nil && command.keyText == nil)
        await end()
    }

    // There's still something to read before that.
    @Test func thePointAsksOnceTheyHaveSomethingNewToLookAt() async throws {
        submits()
        let review = workspace.window()
        defer { review.window.close() }
        await workspace.poll()
        expectEqual(goal, .requestReview)
        workspace.talk.reviews = [try self.review("user-b", of: "a")]
        await workspace.poll()
        expectEqual(goal, .comment("R-user-b"))
        // At the side you can ask them all the same.
        #expect(page.askOffer.people.map(\.login) == ["user-b"])
        await end()
    }

    // MARK: - The sheet

    private enum Way: CaseIterable { case point, side, menu }

    // Each of them opens the same sheet, and opening it sends nothing.
    @Test(arguments: Way.allCases)
    private func everyWayOpensTheSheet(_ way: Way) async throws {
        submits()
        let review = workspace.window()
        defer { review.window.close() }
        await workspace.poll()
        switch way {
        case .point:
            expectEqual(goal, .requestReview)
            page.requestReview()
        case .side:
            let side = hosted(AsideView(page: page), NSSize(width: 236, height: 500))
            defer { side.close() }
            let host = try #require(side.contentView)
            await waitUntil { host.element("Request review\u{2026}") != nil }
            let button = host.element("Request review\u{2026}")
            expectEqual(button?.accessibilityPerformPress?(), true)
            await waitUntil { review.submitting != nil }
        case .menu: #expect(review.run(.review(.requestReview)))
        }
        await review.submitting?.value
        let model = try #require(review.submission)
        #expect(review.sheet != nil && model.heading == "Request review" && model.canAct)
        expectEqual(model.reviewers.map(\.login), ["user-b"])
        #expect(github.calls.isEmpty)
        // The ordinary one doesn't offer it.
        #expect(review.run(.closePanel))
        review.run(.submit)
        await review.submitting?.value
        expectEqual(review.submission?.reviewers, [])
        await end()
    }

    // It doesn't wait for the next look at GitHub, and closing it without a click reads nothing.
    @Test func thePointGoesOnceYouHaveAsked() async throws {
        github.takesRequests(
            on: try Workspace.facts(pr),
            from: ReviewerRules.reviewersToOffer(workspace.talk, viewer: "viewer-a"))
        submits()
        let review = workspace.window()
        defer { review.window.close() }
        await workspace.poll()
        review.run(.requestReview)
        await review.submitting?.value
        #expect(review.run(.closePanel) && !page.facts.isReading)

        review.run(.requestReview)
        await review.submitting?.value
        let model = try #require(review.submission)
        await model.act(click: UserClick())
        #expect(github.requests == [["ID-user-b"]] && model.isSubmitted)
        expectEqual(page.askOffer, .held("nobody to ask"))
        workspace.talk.requested = ["user-b"]
        #expect(goal != nil && review.run(.closePanel) && page.facts.isReading)
        await page.facts.talkRead?.value
        #expect(goal == nil)
        await end()
    }

    // You've pushed while the window was open, so Files is still at the commit before.
    @Test func itIsAboutTheNewestCommit() async throws {
        submits()
        let review = workspace.window()
        defer { review.window.close() }
        await workspace.poll()
        page.files.load()
        await page.files.loading?.value
        let old = workspace.talk.headSHA
        work.asked = [old: ["user-b"]]
        expectEqual(page.askOffer, .held("nobody to ask"))
        let new = try #require(CommitID(String(repeating: "e", count: 40)))
        workspace.head.read.head = new
        workspace.talk.headSHA = new
        await workspace.poll()
        #expect(page.files.now?.head == old && page.askOffer.why == nil)
        review.run(.requestReview)
        await review.submitting?.value
        let model = try #require(review.submission)
        #expect(model.facts.now.head == new && model.reviewers.map(\.login) == ["user-b"])
        await end()
    }

    // MARK: - Pictures

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
    func pictures() async throws {
        submits()
        for width in [900.0, 1280] {
            let review = workspace.window()
            defer { review.window.close() }
            review.window.setContentSize(NSSize(width: width, height: 800))
            page.section = .overview
            await workspace.poll()
            await review.settle { goal == .requestReview }
            review.window.layoutIfNeeded()
            let back = try #require(
                Snapshot.image(of: review.split.view, background: .black))
            try save(back, "request-review-\(Int(width))")
            review.run(.requestReview)
            await review.submitting?.value
            let model = try #require(review.submission)
            let sheet = SubmitView(model: model, page: page) {}.environment(page.sheetRoom)
            try save(
                try await SheetPicture.image(of: sheet, over: back, width: width),
                "request-review-sheet-\(Int(width))")
            review.endSheet()
        }
        await end()
    }

    private func save(_ image: CGImage, _ name: String) throws {
        let folder = try Repo.root().appending(path: ".build/pictures/window")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "\(name).png"))
    }
}
