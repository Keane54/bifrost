import AppKit
import BifrostFoundation
import BifrostTestSupport
import BifrostWindows
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// The page of a fix in the review window (docs/behaviour/review-window.md, "A fix"). How a fix is
// put on the head, reworded and pushed is in FixJourneyTests, with a real repository.
@Suite("a fix in a review", .testTimeLimit)
@MainActor
final class ReviewFixesTests {
    private static let patch =
        [
            "diff --git a/a.txt b/a.txt", "index 1111111..2222222 100644", "--- a/a.txt",
            "+++ b/a.txt", "@@ -1 +1 @@", "-one", "+two",
        ].joined(separator: "\n") + "\n"

    private let folder: TemporaryFolder
    private let store: ReviewsStore
    private let workspace: Workspace
    private let pr: PRKey
    private let item: NodeID
    private var fixes: ReviewFixes { workspace.page.fixes }
    private var writing: ReviewWriting { workspace.page.writing }
    private var applied: [[NodeID]] = []
    // The people each click said yes to by name.
    private var confirmed: [[String]?] = []
    private var reworked: [NodeID] = []
    // The heads the fix doesn't come out the same on.
    private var conflicts: Set<CommitID> = []
    // Why another message can't be saved.
    private var refusal: String?
    private var refusesDiscard = false
    // What Git hands over for the fix.
    private var patch = PatchRead.text(ReviewFixesTests.patch)
    private var patchReads = 0

    init() async throws {
        folder = try TemporaryFolder()
        store = try await ReviewsStore.open(
            layout: ReviewsLayout(
                folder: URL(filePath: folder.realPath + "/reviews", directoryHint: .isDirectory)),
            log: Recorder<StoreEvent>())
        workspace = try Workspace()
        pr = try Workspace.key(1)
        item = try #require(NodeID("T1"))
        let (links, store) = (workspace.links, store)
        links.sendsFixes = true
        links.saved = { store.files[$0] }
        links.type = { store.files.type($0, $1) }
        links.proposals = { [weak self] in self?.flow($0) }
        links.fix = { [weak self] _, change, head in
            guard let self, !conflicts.contains(head.read.head) else {
                return .failure(.doesNotFit(change.owner, "fix: two"))
            }
            return .success(try shown(change, on: head.read.head))
        }
        links.rewordFix = { [weak self] pr, old, message in
            guard let self else { return nil }
            if let refusal { return refusal }
            await store.update { state in
                guard case .change(var change)? = state.prs[pr]?.questions[self.item]?.ask,
                    change.commit == old, let new = CommitID(String(repeating: "9", count: 40))
                else { return }
                (change.commit, change.message) = (new, message)
                state.prs[pr]?.questions[self.item]?.ask = .change(change)
            }
            return nil
        }
    }

    private func flow(_ pr: PRKey) -> ProposalsFlow {
        let (store, item) = (store, item)
        return ProposalsFlow(
            pr: pr, store: store,
            links: ProposalsLinks(
                apply: { [weak self] items, asking, _ in
                    self?.applied.append(items)
                    self?.confirmed.append(asking)
                    await store.update { $0.prs[pr]?.questions[item] = nil }
                    return [item: .done(pushed: nil, unanswered: [], leftOpen: [])]
                },
                rework: { [weak self] item, _ in
                    self?.reworked.append(item)
                    return true
                },
                redoTicket: { _ in false },
                answer: { [weak self] list in
                    if self?.refusesDiscard == true { return false }
                    await store.update { state in
                        for item in list.keys { state.prs[pr]?.questions[item] = nil }
                    }
                    return true
                },
                answerCI: { _ in false }, ciQuestion: { nil }, applying: { [] },
                lacksWorkflowScope: { false }, board: { .none },
                patch: { [weak self] _ in
                    self?.patchReads += 1
                    return self?.patch ?? .missing
                }))
    }

    private func commit(_ letter: String) throws -> CommitID {
        try #require(CommitID(String(repeating: letter, count: 40)))
    }

    private func shown(_ change: HeldChange, on head: CommitID) throws -> FixShown {
        let push = SentPush(
            from: head, to: change.commit,
            fixes: [
                SentFix(
                    id: change.owner, commit: change.commit, name: "fix: two", paths: change.paths)
            ], message: change.message, paths: change.paths, isSigned: false)
        let now = PRNow(key: pr, head: try commit("1"), target: "", tip: try commit("0"))
        return FixShown(push: push, comparison: Workspace.comparison(now, files: 1))
    }

    private func comment(_ id: String, at seconds: Double) throws -> PRComment {
        PRComment(
            id: try #require(NodeID(id)), databaseID: 1,
            author: Author(login: "user-b", isBot: false, association: .member), body: "Two?",
            createdAt: Workspace.now.addingTimeInterval(seconds))
    }

    // A fix for the one conversation, on the first pull request, which opens.
    private func load() async throws {
        let change = try held(item, "1", "fix: two")
        let question = Question(
            text: "Make it two.", ask: .change(change), line: nil, place: "a.txt line 1",
            kind: .thread, at: Workspace.now, seenUntil: Workspace.now)
        let (pr, item) = (pr, item)
        await store.update { state in
            var prState = state.prs[pr] ?? PRState()
            prState.questions[item] = question
            state.prs[pr] = prState
        }
        workspace.talk.threads = [try thread(item)]
        workspace.page.open(pr)
        _ = try await workspace.page.facts.headRead?.value
        await workspace.page.facts.talkRead?.value
    }

    private func held(
        _ owner: NodeID, _ letter: String, _ message: String
    ) throws -> HeldChange {
        HeldChange(
            owner: owner, commit: try commit(letter), base: try commit("a"), message: message,
            paths: ["a.txt"], stat: DiffStat(files: 1, added: 1, removed: 1))
    }

    // Another conversation with a fix.
    private func addThread(_ id: String, _ change: HeldChange) async throws {
        let (pr, node) = (pr, try #require(NodeID(id)))
        let question = Question(
            text: "And here.", ask: .change(change), line: nil, place: "a.txt line 2",
            kind: .thread, at: Workspace.now, seenUntil: Workspace.now)
        await store.update { $0.prs[pr]?.questions[node] = question }
        workspace.talk.threads.append(try thread(node))
        workspace.page.facts.read()
        await waitUntil { self.writing.thread(node) != nil }
    }

    private func thread(_ id: NodeID) throws -> FullThread {
        FullThread(
            thread: PRThread(
                id: id, resolved: false, path: "a.txt", line: 1,
                comments: [try comment("C-\(id.text)", at: 0)]),
            isOutdated: false, diffHunk: "", viewerCanReply: true, viewerCanResolve: true)
    }

    private func openPage() async throws {
        try await load()
        fixes.open(.item(item))
        await waitUntil { self.fixes.canAdd }
    }

    private func change(_ change: @escaping @Sendable (inout Question) -> Void) async {
        let (pr, item) = (pr, item)
        await store.update { state in
            guard var question = state.prs[pr]?.questions[item] else { return }
            change(&question)
            state.prs[pr]?.questions[item] = question
        }
    }

    private var reply: DraftReply? { writing.reply(in: item) }

    private func end() async {
        workspace.page.stop()
        await store.close().value
        folder.remove()
    }

    // MARK: - What's shown

    // The card has both in one line, and the page shows the size by itself.
    @Test func theReasonIsWithoutTheSize() async throws {
        try await openPage()
        let bare = try #require(fixes.waiting.first)
        #expect(bare.card.line != nil && FixText.reason(bare) == nil)
        await change { $0.line = "It has to be two." }
        await waitUntil { self.fixes.waiting.first.flatMap(FixText.reason) != nil }
        expectEqual(fixes.waiting.first.flatMap(FixText.reason), "It has to be two.")
        await end()
    }

    // With nothing but fixes, a row of the main window opens the page of the first one.
    @Test func aRowWithOnlyAFixOpensItsPage() async throws {
        try await load()
        workspace.page.section = .files
        workspace.page.showProposals()
        #expect(fixes.openID == .item(item) && workspace.page.section == .feedback)
        await end()
    }

    // The card has the first lines of it and can push it, and its page opens from there without
    // reading it again.
    @Test func theOneFixOpensInHuginnsCard() async throws {
        workspace.source.agent = AgentFacts(
            row: try AgentWorkTests.row(.mine(.comments, .proposals(proposals: 1, questions: 0))))
        try await load()
        let page = workspace.page
        expectEqual(page.agentWork?.needsYou?.inside, .fix(.item(item)))
        let window = hosted(HuginnCard(page: page), NSSize(width: 800, height: 600))
        defer { window.close() }
        let view = try #require(window.contentView)
        #expect(view.element("Apply and push") == nil)
        try #require(view.element("View fix")?.accessibilityPerformPress?() == true)
        await waitUntil { self.fixes.canApply && view.element("+ let line1 = 1") != nil }
        #expect(!page.isPageOpen && view.element("Apply and push") != nil)
        let shown = try #require(fixes.current)
        page.open(fix: .item(item))
        #expect(page.isPageOpen && fixes.current == shown)
        page.closePage()
        #expect(!page.isPageOpen && fixes.current == shown)
        // What you'd like changed has its box in there too.
        fixes.revise()
        fixes.type(notes: "Three.")
        await waitUntil { view.element("Send to Huginn") != nil }
        page.open(try Workspace.key(2))
        #expect(fixes.openID == nil)
        await end()
    }

    // It counts on the tab, so it's among what isn't sent.
    @Test func aFixInYourDraftHasARow() async throws {
        try await openPage()
        fixes.addToDraft()
        let page = workspace.page
        page.closePage()
        let window = hosted(DraftView(page: page), NSSize(width: 800, height: 600))
        defer { window.close() }
        let view = try #require(window.contentView)
        func press(_ name: String) { _ = view.element(name)?.accessibilityPerformPress?() }
        await waitUntil { view.element("fix: two, Fix") != nil }
        #expect(view.element("1 not sent") != nil && !page.hasNoFeedback)
        press("fix: two, Fix")
        await waitUntil { view.element("View fix") != nil }
        press("View fix")
        #expect(fixes.isOpen && fixes.openID == .item(item))
        page.closePage()
        press("Remove")
        await waitUntil { view.element("1 not sent") == nil }
        #expect(writing.draft.fixes.isEmpty)
        await end()
    }

    // Somebody pushed. As long as the fix comes out the same it's shown on the new head, and else
    // the page says which commit came, keeps the lines to read and offers nothing.
    @Test func aPushIsNamedUnlessTheFixComesOutTheSame() async throws {
        try await openPage()
        let first = try #require(fixes.current)
        #expect(first.push.from == (try commit("a")) && fixes.problem == nil)
        #expect(fixes.waiting.map(\.id) == [.item(item)] && fixes.fix(for: item) != nil)
        let drawing = fixes.code.comparisonID

        workspace.head.read.head = try commit("c")
        await workspace.poll()
        await waitUntil { self.fixes.canAdd && self.fixes.current != first }
        expectEqual(fixes.current?.push.from, (try commit("c")))
        // The same lines aren't drawn again.
        expectEqual(fixes.code.comparisonID, drawing)

        conflicts = [try commit("d")]
        workspace.head.read.head = try commit("d")
        await workspace.poll()
        await waitUntil { self.fixes.problem != nil }
        expectEqual(fixes.problem, .newCommit(try commit("d")))
        #expect(fixes.current == nil && fixes.drawn != nil && !fixes.canAdd)
        fixes.addToDraft()
        #expect(writing.draft.fixes.isEmpty)
        await end()
    }

    // Git was busy, so the page asks again by itself until it gets the change, and no longer.
    @Test func aPatchThatCouldntBeReadIsReadAgain() async throws {
        patch = .unread
        try await load()
        fixes.open(.item(item))
        await waitUntil { self.fixes.problem != nil }
        #expect(fixes.problem == .notRead(nil) && !fixes.canAdd && patchReads == 1)
        await workspace.clock.waitForSleepers(1)
        workspace.clock.advance(by: ReviewFixes.patchWait)
        await waitUntil { self.patchReads == 2 }
        #expect(fixes.problem == .notRead(nil))
        patch = .text(Self.patch)
        // The next wait starts once that read is through.
        await workspace.clock.waitForSleepers(1)
        workspace.clock.advance(by: ReviewFixes.patchWait)
        await waitUntil { self.fixes.canAdd }
        #expect(fixes.problem == nil && patchReads == 3)
        await end()
    }

    // A file that can't be loaded is something nobody has seen, so the fix waits for it.
    @Test func aFileThatCantBeLoadedHoldsTheFix() async throws {
        workspace.unloadable = ["Sources/File0.swift"]
        try await openPage()
        fixes.code.heard(.needs(path: "Sources/File0.swift"))
        await fixes.code.diffs["Sources/File0.swift"]?.value
        #expect(!fixes.code.unloaded.isEmpty && !fixes.canAdd)
        expectEqual(fixes.code.shown.first?.folded, true)
        workspace.unloadable = []
        fixes.code.fold("Sources/File0.swift")
        await fixes.code.diffs["Sources/File0.swift"]?.value
        #expect(fixes.canAdd && fixes.code.shown.first?.diff != nil)
        await end()
    }

    // MARK: - Your draft

    // The answer goes with its fix. Without the fix it waits, and it comes back with it, or goes
    // alone once you've finished it yourself. Resolve never touches the fix.
    @Test func aFixTakesItsReplyAlong() async throws {
        try await openPage()
        let shown = try #require(fixes.open)
        let goes = [
            ReadyFix.Answer(
                conversation: item, text: FixText.reply, isFinished: true, resolves: true)
        ]
        expectEqual(fixes.answers(to: shown), goes)
        fixes.addToDraft()
        #expect(fixes.answers(to: shown) == goes && writing.isTicked(item))
        expectEqual(
            writing.draft.resolves,
            [ResolveTick(conversation: item, lastSeen: Workspace.now, fix: item)])
        let fix = DraftFix(id: item, commit: try commit("1"))
        #expect(writing.draft.fixes == [fix] && !fixes.canAdd && fixes.canTakeOut)
        #expect(reply?.text == FixText.reply && reply?.finished == true && reply?.fix == item)
        expectEqual(reply?.lastSeen, Workspace.now)
        writing.resolve(item, false)
        #expect(writing.draft.fixes == [fix] && fixes.answers(to: shown).first?.resolves == false)
        fixes.takeOut()
        fixes.addToDraft()
        #expect(writing.isTicked(item))

        fixes.takeOut()
        #expect(writing.draft.fixes.isEmpty && reply?.finished == false)
        // Nothing would be fixed, so nothing is resolved either.
        #expect(!writing.isTicked(item))
        expectEqual(reply.map(writing.draft.lacksFix), true)
        fixes.addToDraft()
        #expect(writing.draft.replies.count == 1 && reply?.finished == true)
        expectEqual(reply.map(writing.draft.lacksFix), false)

        fixes.takeOut()
        let id = try #require(reply?.id)
        writing.edit(id)
        writing.type(id, "I'll do this later.")
        writing.finish(id)
        #expect(reply?.finished == true && reply?.fix == nil && !writing.isTicked(item))
        // What you've written there is the answer then.
        fixes.addToDraft()
        #expect(reply?.text == "I'll do this later." && reply?.fix == item)
        await end()
    }

    // Until the conversations have been read nobody knows which one it answers.
    @Test func aFixWaitsForItsConversations() async throws {
        let talk = workspace.links.talk
        workspace.links.talk = { _ in throw CancellationError() }
        try await load()
        fixes.open(.item(item))
        await waitUntil { self.fixes.current != nil }
        #expect(!fixes.hasConversations && !fixes.canAdd)
        // An Apply doesn't wait for them, so its question only says what's sure.
        let going = fixes.going(with: try #require(fixes.open))
        #expect(going.map(\.kind) == [.reply, .request] && going.allSatisfy { $0.place == nil })
        #expect(going.last?.name == nil && going.last?.note == FixText.asksSomebody)
        fixes.addToDraft()
        #expect(writing.draft.isSpent)
        workspace.links.talk = talk
        workspace.page.facts.read()
        await waitUntil { self.fixes.canAdd }
        // An older read may not have the one it answers either. Opening the page asks again.
        workspace.links.talk = { _ in throw CancellationError() }
        workspace.page.facts.read()
        await workspace.page.facts.talkRead?.value
        #expect(workspace.page.facts.talk?.value != nil && !fixes.canAdd)
        fixes.close()
        workspace.links.talk = talk
        fixes.open(.item(item))
        await waitUntil { self.fixes.canAdd }
        await end()
    }

    // Another fix is in your draft already. Both go as one commit, each with its own reply, and
    // taking one out leaves the other with what belongs to it.
    @Test func twoFixesGoTogether() async throws {
        let other = try #require(NodeID("T2"))
        try await load()
        try await addThread("T2", held(other, "2", "fix: three"))
        for id in [other, item] {
            fixes.open(.item(id))
            await waitUntil { self.fixes.canAdd && self.fixes.openID == .item(id) }
            fixes.addToDraft()
        }
        expectEqual(writing.draft.fixes.map(\.id), [other, item])
        expectEqual(writing.draft.replies.map(\.fix), [other, item])
        let shown = try #require(fixes.open)
        #expect(fixes.others(than: shown) == 1 && !fixes.isShared(shown))
        #expect(FixText.joins(1).contains("one commit with the other fix"))

        fixes.takeOut()
        #expect(writing.draft.fixes.map(\.id) == [other] && fixes.others(than: shown) == 1)
        #expect(writing.isTicked(other) && !writing.isTicked(item))
        #expect(writing.reply(in: other)?.finished == true && reply?.finished == false)
        await end()
    }

    // One fix for two conversations: it's in the draft once, with an answer in each. Discarding it
    // from the one leaves it with the other, and so does what you've typed for its message.
    @Test func aFixForTwoConversationsAnswersBoth() async throws {
        let other = try #require(NodeID("T2"))
        try await load()
        try await addThread("T2", held(item, "1", "fix: two"))
        fixes.open(.item(item))
        await waitUntil { self.fixes.canAdd }
        let shown = try #require(fixes.open)
        #expect(fixes.isShared(shown) && fixes.answers(to: shown).count == 2)
        let going = fixes.going(with: shown).filter { $0.kind != .request }
        #expect(Set(going.map(\.id)) == ["T1", "T2"] && going.allSatisfy { $0.kind == .reply })
        #expect(going.allSatisfy { $0.text == "Fixed by \u{2026}" && $0.place == "a.txt:1" })
        fixes.addToDraft()
        expectEqual(writing.draft.fixes.map(\.id), [item])
        expectEqual(Set(writing.draft.replies.map(\.conversation)), [item, other])
        #expect(writing.isTicked(item) && writing.isTicked(other))
        fixes.takeOut()
        #expect(writing.draft.replies.allSatisfy { !$0.finished })
        #expect(writing.draft.resolves.isEmpty)

        fixes.editMessage()
        fixes.type(message: "half a")
        await fixes.discard()
        #expect(!fixes.isOpen && fixes.all.map(\.id) == [.item(other)])
        fixes.open(.item(other))
        expectEqual(fixes.typedMessage, "half a")
        expectEqual(fixes.open.map(fixes.isShared), false)
        await end()
    }

    // The sheet before a push shows the words the Apply posts, also under a comment outside a
    // conversation, where they come after a quote of it.
    @Test func theSheetShowsWhatAPushSays() async throws {
        workspace.source.list.account = "viewer-a"
        try await openPage()
        let outside = try #require(NodeID("C-9"))
        let question = Question(
            text: "Two?", ask: .change(try held(item, "1", "fix: two")), line: nil, place: "",
            kind: .comment, at: Workspace.now, seenUntil: Workspace.now)
        let pr = pr
        await store.update { $0.prs[pr]?.questions[outside] = question }
        workspace.talk.comments = [try comment("C-9", at: 0)]
        workspace.page.facts.read()
        await waitUntil { self.workspace.page.facts.talk?.value?.comments.isEmpty == false }

        let going = fixes.going(with: try #require(fixes.open))
        let said = try #require(going.first { $0.kind == .comment })
        #expect(going.count == 2 && said.place == "user-b\u{2019}s comment outside a conversation")

        let id = try commit("1")
        let post = OutboxPost(
            id: "comment", state: .todo,
            write: .comment(
                item: outside, quote: ReplyText.quoted("Two?"), text: nil, by: id, comment: nil))
        let outbox = Outbox(
            headSHA: id, mergeBase: id, startedAt: Workspace.now, seen: [:], posts: [post])
        let posted = try #require(OutboxRules.body(of: post, in: outbox))
        expectEqual(said.text?.replacing("\u{2026}", with: id.short), posted)
        await end()
    }

    // Being asked for a review is a notification, so the sheet names everybody who gets one.
    // Somebody whose other conversation stays open isn't asked.
    @Test func theSheetNamesWhoIsAskedAgain() async throws {
        workspace.source.list.account = "viewer-a"
        workspace.talk.decisions = ["user-b", "user-c", "user-d"].map {
            FullPR.Decision(
                login: $0, userID: NodeID("U_\($0)"), isBot: false,
                state: $0 == "user-d" ? .approved : .changesRequested)
        }
        try await openPage()
        var asked: [SheetText.Going] {
            fixes.open.map(fixes.going)?.filter { $0.kind == .request } ?? []
        }
        expectEqual(asked.map(\.name), ["user-b", "user-c"])
        #expect(asked.allSatisfy { $0.note == FixText.asksAgain })
        let named = try fixes.asked(with: #require(fixes.open))
        expectEqual(named, ["user-b", "user-c"])

        var open = try thread(try #require(NodeID("T9")))
        open.thread.comments[0].author.login = "user-c"
        workspace.talk.threads.append(open)
        workspace.page.facts.read()
        await waitUntil { asked.count == 1 }
        expectEqual(asked.map(\.name), ["user-b"])

        workspace.talk.decisions = []
        workspace.page.facts.read()
        await waitUntil { asked.isEmpty }
        expectEqual(fixes.open.map(fixes.going)?.map(\.kind), [.reply])

        // The yes is for the names that were on the sheet, whatever has been read since.
        await fixes.apply(try #require(fixes.current?.push), asking: named, click: UserClick())
        #expect(applied == [[item]] && confirmed == [named])
        await end()
    }

    // Somebody resolved the conversation, so nothing counts the fix any more, and it leaves the
    // draft. Brought back, it's an ordinary one again.
    @Test func anUnusedFixIsQuietEverywhere() async throws {
        try await openPage()
        fixes.addToDraft()
        await change { $0.thread = .resolved }
        await waitUntil { self.writing.draft.fixes.isEmpty }
        #expect(reply?.finished == false && reply.map(writing.draft.lacksFix) == true)
        #expect(fixes.waiting.isEmpty && fixes.unused.map(\.id) == [.item(item)])
        let state = try #require(store.state.prs[pr])
        expectEqual(ProposalRules.openCounts(state).proposals, 0)
        await fixes.bringBack()
        #expect(fixes.waiting.count == 1 && fixes.unused.isEmpty)
        await end()
    }

    // A submission that isn't finished has the fix, so nothing here takes it out, also when its
    // card has gone after the push.
    @Test func aSubmissionKeepsItsFix() async throws {
        try await openPage()
        fixes.addToDraft()
        let push = try #require(fixes.current?.push)
        let draft = writing.draft
        let list = try Submission.list(
            draft, nil, on: try Workspace.facts(pr), mergeBases: [try commit("b")],
            account: "user-a", isOwn: true, known: [],
            fixes: MadeFixes(draft: draft.fixes, push: push, mayHold: nil), at: Workspace.now,
            shows: { _ in true }
        ).get()
        #expect(await store.files.save(pr) { _ = $0.start(list) })
        #expect(!fixes.canTakeOut)
        fixes.takeOut()
        let (pr, item) = (pr, item)
        await store.update { $0.prs[pr]?.questions[item] = nil }
        await waitUntil { self.fixes.problem == .gone }
        expectEqual(writing.draft, draft)
        await end()
    }

    // MARK: - The message

    // While you change it nothing goes. What you type is a text of yours in the file, also when you
    // leave or it can't be saved, and the commit only gets it from Save message.
    @Test func theMessageIsSavedAndNeverLost() async throws {
        try await openPage()
        refusal = "Not now."
        fixes.editMessage()
        #expect(fixes.focus == .message && fixes.typedMessage == "fix: two" && !fixes.canAdd)
        fixes.type(message: "fix: make it two")
        expectEqual(store.files[pr].messages, [item: "fix: make it two"])
        fixes.saveMessage()
        await fixes.saving?.value
        #expect(fixes.messageProblem == "Not now." && fixes.typedMessage == "fix: make it two")
        refusal = nil
        workspace.page.open(try Workspace.key(2))
        #expect(!fixes.isOpen && fixes.typedMessage == nil)

        try await openAgain()
        #expect(fixes.typedMessage == "fix: make it two" && fixes.message == "fix: two")
        #expect(fixes.open?.change.commit == (try commit("1")) && !fixes.canAdd)
        fixes.saveMessage()
        await fixes.saving?.value
        #expect(store.files[pr].messages.isEmpty)
        await waitUntil { self.fixes.canAdd }
        #expect(fixes.message == "fix: make it two" && fixes.typedMessage == nil)
        expectEqual(fixes.current?.push.message, "fix: make it two")
        fixes.addToDraft()
        #expect(writing.draft.fixes.first?.commit == (try commit("9")) && !fixes.canEditMessage)
        await end()
    }

    // Esc and leaving only close a box with nothing new in it.
    @Test func aBoxWithNothingNewInItCloses() async throws {
        try await openPage()
        fixes.editMessage()
        fixes.leaveMessage()
        #expect(fixes.typedMessage == nil && fixes.canAdd && store.files[pr].messages.isEmpty)
        fixes.editMessage()
        fixes.type(message: "half a")
        fixes.leaveMessage()
        expectEqual(fixes.typedMessage, "half a")
        fixes.cancelMessage()
        #expect(fixes.typedMessage == nil && store.files[pr].messages.isEmpty)
        await end()
    }

    // A later fix for the same comment has a message of its own. The box still has what you typed
    // for the one before, so the page says what the commit has now.
    @Test func anOldTextDoesntHideTheNewMessage() async throws {
        try await openPage()
        fixes.editMessage()
        #expect(fixes.messageAboveBox == nil)
        fixes.type(message: "fix: make it two")
        let new = try held(item, "2", "fix: three")
        await change { $0.ask = .change(new) }
        await waitUntil { self.fixes.current?.push.to == new.commit }
        #expect(fixes.typedMessage == "fix: make it two" && fixes.messageAboveBox == "fix: three")
        fixes.cancelMessage()
        #expect(fixes.messageAboveBox == nil && fixes.message == "fix: three")
        await end()
    }

    private func openAgain() async throws {
        workspace.page.open(pr)
        _ = try await workspace.page.facts.headRead?.value
        await workspace.page.facts.talkRead?.value
        fixes.open(.item(item))
        await waitUntil { self.fixes.current != nil }
    }

    // MARK: - What's switched off

    // In a build that only reads nothing is pushed, no agent starts and no fix gets into the draft.
    // One that's in there already can be taken out. Discard only changes what Bifrost keeps, and
    // another flow of the pull request shows it as well.
    @Test func nothingGoesWhileItIsSwitchedOff() async throws {
        try await openPage()
        fixes.addToDraft()
        expectEqual(workspace.page.writing.draft.fixes.count, 1)
        #expect(!ReviewPageLinks().sendsFixes)
        workspace.links.sendsFixes = false
        fixes.takeOut()
        #expect(workspace.page.writing.draft.fixes.isEmpty && !fixes.canAdd)
        fixes.addToDraft()
        #expect(workspace.page.writing.draft.fixes.isEmpty)
        await fixes.apply(try #require(fixes.current?.push), asking: nil, click: UserClick())
        fixes.revise()
        #expect(!fixes.canApply && fixes.notes == nil)
        #expect(applied.isEmpty && reworked.isEmpty)
        let other = flow(pr)
        expectEqual(other.cards.count, 1)
        // One that doesn't go through leaves everything as it was, what you've typed too.
        fixes.editMessage()
        fixes.type(message: "half a")
        refusesDiscard = true
        await fixes.discard()
        #expect(fixes.isOpen && fixes.typedMessage == "half a")
        refusesDiscard = false
        await fixes.discard()
        #expect(store.files[pr].messages.isEmpty)
        #expect(other.cards.isEmpty && !fixes.isOpen && fixes.all.isEmpty)
        await end()
    }

    @Test func onceItIsOnAnApplySaysWhatWent() async throws {
        try await openPage()
        fixes.revise()
        fixes.type(notes: "Shorter.")
        #expect(fixes.notes == "Shorter." && fixes.focus == .notes)
        fixes.cancelNotes()
        // One in the draft goes with that.
        fixes.addToDraft()
        #expect(!fixes.canApply)
        fixes.takeOut()
        let push = try #require(fixes.current?.push)
        await fixes.apply(push, asking: nil, click: UserClick())
        #expect(applied == [[item]] && fixes.waiting.isEmpty)
        expectEqual(fixes.open?.card.phase.text, ProposalTexts.pushed(try commit("1")))
        #expect(fixes.problem == nil && fixes.drawn != nil)
        // It's on the branch, so a second yes to the same question does nothing.
        #expect(!fixes.canApply(push))
        await fixes.apply(push, asking: nil, click: UserClick())
        expectEqual(applied, [[item]])
        await end()
    }

    // The window closes and opens again, which is a page of its own.
    @Test func whatYouWantChangedIsThereInTheNextWindow() async throws {
        try await openPage()
        fixes.revise()
        fixes.type(notes: "Shorter.")
        workspace.page.stop()
        let next = ReviewPage(
            links: workspace.links, clock: workspace.clock, now: { Workspace.now }, zone: .gmt)
        next.open(pr)
        _ = try? await next.facts.headRead?.value
        next.fixes.open(.item(item))
        expectEqual(next.fixes.notes, "Shorter.")
        next.stop()
        await end()
    }

    // The sheet can still be up when the fix changes under it. A yes that comes then is for the
    // push it asked about, so it never sends the one that took its place.
    @Test func aLateYesNeverPushesAnotherFix() async throws {
        try await openPage()
        let first = try #require(fixes.current?.push)
        #expect(fixes.canApply(first))

        // The agent made another one for the same comment.
        let new = try held(item, "2", "fix: three")
        await change { $0.ask = .change(new) }
        #expect(!fixes.canApply(first))
        await fixes.apply(first, asking: nil, click: UserClick())
        await waitUntil { self.fixes.canApply }
        let second = try #require(fixes.current?.push)
        #expect(second.to == new.commit && !fixes.canApply(first))
        await fixes.apply(first, asking: nil, click: UserClick())
        #expect(applied.isEmpty && fixes.canApply(second))

        // Somebody pushed, so the same fix goes on another commit than the sheet said.
        workspace.head.read.head = try commit("c")
        await workspace.poll()
        await waitUntil { self.fixes.canApply && self.fixes.current?.push != second }
        let third = try #require(fixes.current?.push)
        #expect(third.to == second.to && !fixes.canApply(second))
        await fixes.apply(second, asking: nil, click: UserClick())
        #expect(applied.isEmpty && fixes.canApply(third))

        // It was pushed or discarded elsewhere.
        let (pr, item) = (pr, item)
        await store.update { $0.prs[pr]?.questions[item] = nil }
        #expect(fixes.problem == .gone && !fixes.canApply(third))
        await fixes.apply(third, asking: nil, click: UserClick())
        #expect(applied.isEmpty)
        await end()
    }

    // MARK: - In the window

    // The page is over the view you came from, and the keys about files don't reach the ones
    // behind it. Esc brings you back.
    @Test func thePageCoversTheFilesAndEscLeavesIt() async throws {
        try await load()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(pr)
        fixes.open(.item(item))
        await review.settle { review.split.content.showsPage }
        #expect(!workspace.page.showsFiles && !review.menuState.can(.viewed))
        #expect(!review.menuState.can(.comment))
        await review.settle {
            (review.split.content.focusTarget?.enclosingScrollView as? CodeView)?.hasLines == true
        }
        try review.press("Escape")
        await review.settle { !review.split.content.showsPage }
        #expect(workspace.page.showsFiles && workspace.page.section == .files)
        // Its own view as well, when that's where you were.
        fixes.open(.item(item))
        try review.press("3")
        #expect(!fixes.isOpen && workspace.page.showsFiles)
        await end()
    }
}
