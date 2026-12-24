// What the submission sheet shows and offers (SubmitModel), apart from how it looks. What it sends
// is in SubmitterTests.
import BifrostFoundation
import BifrostReviews
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

@MainActor
@Suite("The submission sheet", .testTimeLimit)
struct SubmitModelTests {
    private let folder: TemporaryFolder
    private let store: ReviewsStore
    private let github = FakeGitHub()
    private let turns = PRTurns()
    private let pr: PRKey
    private let now: PRNow

    init() async throws {
        folder = try TemporaryFolder()
        store = try await ReviewsStore.open(
            layout: ReviewsLayout(
                folder: URL(filePath: folder.realPath + "/reviews", directoryHint: .isDirectory)),
            log: Recorder<StoreEvent>())
        pr = try #require(PRKey(text: "Owner-A/Repo-A#7"))
        now = try Workspace.facts(pr)
    }

    private func model(
        _ look: ComparisonShown?, sends: Bool = true, isOwn: Bool = false
    ) -> SubmitModel {
        SubmitModel(
            pr: pr,
            facts: SubmitFacts(
                now: now, mergeBases: [now.tip], account: "viewer-a", isOwn: isOwn, known: [],
                shows: { _ in true }),
            look: look,
            submitter: Submitter(
                sends: sends, sendsFixes: sends,
                files: store.files, github: GitHubClient(access: github),
                writes: ReviewWrites(files: store.files, clock: ManualClock()), turns: turns,
                pause: {}),
            files: store.files)
    }

    private func look(notRead: Set<String> = []) throws -> ComparisonShown {
        try #require(
            ComparisonShown(Workspace.comparison(now, files: 5, unread: notRead), opened: []))
    }

    private func end() async {
        await store.close().value
        folder.remove()
    }

    // The button names the commit and the branch it approves. When the comparison on the screen is
    // another one, or none, the choice to approve goes with it, and the draft stays.
    @Test func approveGoesWithTheLook() async throws {
        let model = model(nil, sends: false)
        #expect(!model.canAct && model.status == "Nothing to submit." && !model.needsDecision)
        expectEqual(model.heading, "Submit review")
        model.summary = "Looks right."
        #expect(model.needsDecision)
        // The empty choice says that by itself.
        #expect(!model.canAct && model.whyNot(nil) == "Choose Comment or Request changes.")
        // With no comparison on the screen there's nothing to approve.
        model.choose(.approve)
        #expect(model.choice == nil && !model.canChoose(.approve))
        model.look = try look()
        model.choose(.approve)
        #expect(model.canAct && model.button == "Approve aaaaaaa for main" && !model.needsDecision)
        expectEqual(model.operations.map(\.title), ["Approve"])

        model.look = nil
        #expect(model.choice == nil && !model.canAct && model.summary == "Looks right.")
        model.choose(.comment)
        #expect(model.canAct && model.button == "Submit comments")
        await model.act(click: UserClick())
        #expect(model.stop == .switchedOff && github.calls.isEmpty)
        #expect(model.summary == "Looks right." && !model.isLocked)
        await end()
    }

    // The trial build only sends comments, and says where to approve.
    @Test func onlyCommentsLeavesTheOtherTwoOff() async throws {
        let model = model(try look(notRead: ["Sources/File0.swift"]))
        #expect(model.whyOff == nil && model.notRead != nil)
        model.onlyComments = true
        model.summary = "Looks right."
        for choice in [SubmitModel.Choice.approve, .requestChanges] {
            model.choose(choice)
            #expect(!model.canChoose(choice))
        }
        // It's the only one there is, so nobody has to choose it.
        #expect(model.choice == .comment && !model.needsDecision && model.whyNot("Wait") == nil)
        expectEqual(model.whyOff, "Off in this build. Approve on GitHub for now.")
        #expect(model.notRead == nil)
        model.choose(.comment)
        #expect(model.canAct && model.button == "Submit comments")

        let own = self.model(try look(), isOwn: true)
        own.onlyComments = true
        #expect(own.whyOff == nil && !own.canChoose(.approve) && own.canChoose(.comment))
        await end()
    }

    // Bifrost quit after the reply and before the approval. With its comparison on the screen again
    // Post remaining still doesn't approve, as nobody has chosen that since.
    @Test func aRestartTakesTheChoiceToApproveAway() async throws {
        let look = try look()
        var draft = ReviewDraft()
        draft.summary = "Looks right."
        draft.replies = [
            DraftReply(
                conversation: try #require(NodeID("t1")), lastSeen: Workspace.now, text: "Yes.",
                finished: true)
        ]
        let list = try Submission.list(
            draft, .approve(look), on: now, mergeBases: [now.tip], account: "viewer-a",
            isOwn: false, known: [], at: Workspace.now, shows: { _ in true }
        ).get()
        let reply = try #require(list.operations.first)
        #expect(
            await store.files.save(pr) {
                $0.draft = draft
                _ = $0.start(list)
                _ = $0.willSend(reply.id, before: [], at: Workspace.now)
                _ = $0.settle(reply.id, .there("c1"))
            })

        let model = model(look)
        #expect(model.button == "Post remaining" && model.heading == "1 sent \u{00b7} 1 not sent")
        await model.act(click: UserClick())
        #expect(model.stop == .held(.notLooked) && github.calls.isEmpty)
        // It's the approval or nothing, as the rest of the list is as it was.
        #expect(!model.canChoose(.comment) && model.canChoose(.approve))
        model.choose(.approve)
        expectEqual(model.button, "Approve aaaaaaa for main")
        // Another comparison takes it away here too.
        model.look = nil
        #expect(model.choice == nil && model.button == "Post remaining")
        model.look = look
        model.choose(.approve)
        await model.act(click: UserClick())
        // It has got as far as the reads, which this GitHub doesn't answer.
        guard case .readFailed? = model.stop else {
            Issue.record("It stopped at \(String(describing: model.stop)).")
            return
        }
        #expect(!github.calls.isEmpty)
        await end()
    }

    // The files Git was too slow for are named and don't stop the approval. Opening one of them is
    // no other comparison.
    @Test func whatNobodyCouldSeeIsNamed() async throws {
        let paths = (0...4).map { "Sources/File\($0).swift" }
        let model = model(try look(notRead: Set(paths)))
        model.choose(.approve)
        expectEqual(
            model.notRead,
            "Not shown, as Git took too long: Sources/File0.swift, "
                + "Sources/File1.swift, Sources/File2.swift and 2 more")
        model.look = try look(notRead: [paths[4]])
        expectEqual(model.notRead, "Not shown, as Git took too long: Sources/File4.swift")
        #expect(model.choice == .approve && model.canAct)
        model.look = try look()
        #expect(model.notRead == nil && model.choice == .approve)
        await end()
    }

    // The sheet closes, or you press Cancel, while the click waits for a round.
    @Test func closingTakesAWaitingClickBack() async throws {
        let model = model(nil)
        model.summary = "Two points."
        model.choose(.comment)
        await turns.take(pr)
        let click = Task { await model.act(click: UserClick()) }
        while !model.isWaiting { await Task.yield() }
        #expect(model.isLocked && model.status == "Waiting for updates to finish")
        expectEqual(model.whyNot(nil), model.status)
        model.stopWaiting()
        #expect(!model.isLocked && model.canAct && model.summary == "Two points.")
        turns.give(pr)
        await click.value
        #expect(github.calls.isEmpty && store.files[pr].submission == nil)
        await end()
    }

    // The button is never grey without a word beside it.
    @Test func everythingThatTurnsTheButtonOffIsSaid() async throws {
        let model = model(try look())
        let conversation = try #require(NodeID("t1"))
        func note(_ text: String, on commit: CommitID? = nil) -> DraftNote {
            DraftNote(
                anchor: Anchor(
                    commit: commit ?? now.head, base: now.tip,
                    place: FindingPlace(path: "Sources/File0.swift", line: 2, side: .right),
                    text: "x"), text: text, finished: true)
        }
        func reply(_ text: String) -> DraftReply {
            DraftReply(
                conversation: conversation, lastSeen: Workspace.now, text: text, finished: true)
        }
        func why(_ write: (inout ReviewDraft) -> Void) -> String? {
            store.files.type(pr) {
                $0.draft = ReviewDraft()
                write(&$0.draft)
            }
            expectEqual((model.whyNot(nil) == nil), model.canAct)
            return model.whyNot(nil)
        }
        let long = String(repeating: "a", count: ReviewResult.maxReviewBody + 1)
        expectEqual(why { _ in }, "Nothing to submit.")
        #expect(why { $0.replies = [reply("Yes.")] } == nil)
        expectEqual(why { $0.comments = [note("Why?")] }, SubmissionProblem.noDecision.message)
        expectEqual(model.whyNot("Wait"), "Choose Comment or Request changes.")

        model.choose(.requestChanges)
        expectEqual(why { $0.comments = [note("Why?")] }, "Request changes needs a summary.")
        model.choose(.comment)
        #expect(why { $0.comments = [note("Why?")] } == nil)
        expectEqual(why { $0.comments = [note(" ")] }, "A comment or reply is empty.")
        expectEqual(why { $0.replies = [reply("")] }, "A comment or reply is empty.")
        expectEqual(why { $0.summary = long }, "The summary is too long for GitHub.")
        expectEqual(
            why { $0.comments = [note(long)] }, "A comment or reply is too long for GitHub.")
        expectEqual(
            why { $0.replies = [reply("Yes."), reply("No.")] },
            "A conversation has two replies. Put them in one.")
        expectEqual(
            why { $0.comments = [note("Why?", on: now.tip)] },
            "1 comment is on lines that have changed.")
        model.facts.shows = { _ in false }
        expectEqual(
            why { $0.comments = [note("Why?")] },
            "1 comment is on lines GitHub doesn't take comments on.")

        // An approval waits for what only the page knows, and for the changes on the screen.
        model.choose(.approve)
        #expect(why { _ in } == nil && model.whyNot("Checks must pass") == "Checks must pass")
        model.facts.mergeBases = []
        expectEqual(why { _ in }, SubmissionProblem.otherChanges)
        await end()
    }

    // The sheet has the fixes as one commit before anything can go. Something in them that may be
    // secret takes a click of its own.
    @Test func theFixesAreReadyBeforeTheClick() async throws {
        let submitter = Submitter(
            sends: false, sendsFixes: false,
                files: store.files, github: GitHubClient(access: github),
            writes: ReviewWrites(files: store.files, clock: ManualClock()), turns: turns, pause: {})
        let reviewer = AskedReviewer(login: "user-b", id: try #require(NodeID("U_b")))
        let model = SubmitModel(
            pr: pr,
            facts: SubmitFacts(
                now: now, mergeBases: [now.tip], account: "viewer-a", isOwn: true, known: [],
                reviewers: [reviewer], shows: { _ in true }),
            look: nil, submitter: submitter, files: store.files)
        // With no fix there's nothing new to look at, so nobody's offered.
        #expect(model.reviewers.isEmpty && model.operations.isEmpty && !model.canAct)
        expectEqual(model.heading, "Submit comments")

        let fix = DraftFix(id: try #require(NodeID("t1")), commit: now.tip)
        #expect(await store.files.save(pr) { $0.draft.include(fix) })
        #expect(model.reviewers == [reviewer] && model.asks(reviewer))
        #expect(!model.canAct && model.status == "Preparing the fixes\u{2026}")
        expectEqual(model.whyNot(nil), model.status)
        await model.prepare()
        #expect(!model.canAct && model.status == ProposalTexts.notNow(.notReady))
        expectEqual(model.whyNot(nil), model.status)

        let work = Fixes(
            made: MadeFixes(
                draft: [fix],
                push: SentPush(
                    from: now.head, to: now.tip,
                    fixes: [
                        SentFix(id: fix.id, commit: fix.commit, name: "fix: two", paths: ["a"])
                    ],
                    message: "fix: two", paths: ["a"], isSigned: false),
                mayHold: .token))
        submitter.fixes = work
        await model.prepare()
        #expect(!model.canAct && model.remedies == [.accept])
        #expect(model.changes.map(\.name) == ["fix: two"] && model.changes.first?.paths == ["a"])
        expectEqual(model.status, "Check this before it's posted, as it may contain a token.")
        expectEqual(model.whyNot(nil), model.status)
        model.run(.accept, click: UserClick())
        #expect(model.canAct && model.button == "Push fixes and submit" && model.remedies.isEmpty)
        expectEqual(model.operations.map(\.title), ["Push fixes", "Request review"])
        expectEqual(model.operations.first?.texts, ["fix: two"])
        model.ask(reviewer, false)
        #expect(model.button == "Push fixes" && model.operations.map(\.title) == ["Push fixes"])
        // The next sheet still knows, for as long as the draft is there.
        let next = SubmitModel(
            pr: pr, facts: model.facts, look: nil, submitter: submitter, files: store.files)
        #expect(!next.asks(reviewer))
        store.files.type(pr) { $0.draft.summary = "One more." }
        #expect(!next.asks(reviewer))
        store.files.type(pr) { $0.draft = ReviewDraft() }
        #expect(next.asks(reviewer))
        model.facts.isOwn = false
        #expect(model.reviewers.isEmpty)
        withExtendedLifetime(work) {}
        await end()
    }
}

@MainActor
private final class Fixes: FixWork {
    let made: MadeFixes

    init(made: MadeFixes) { self.made = made }

    func putTogether(
        _ fixes: [DraftFix], on head: CommitID, of pr: PRKey
    ) async -> Result<MadeFixes, FixProblem> { .success(made) }
    func refusal(
        of push: SentPush, on pr: PRKey, checked: Set<NodeID>, shown: [NodeID: Date]
    ) async -> String? { nil }
    func push(
        _ push: SentPush, on pr: PRKey, sends: Bool
    ) async throws(PushRefusal) -> CommitID { throw .target }
    func landed(_ push: SentPush, on pr: PRKey) async {}
    func asked(_ people: [AskedReviewer], for commit: CommitID, on pr: PRKey) async {}
    func askedAlready(for commit: CommitID, on pr: PRKey) -> Set<String> { [] }
}
