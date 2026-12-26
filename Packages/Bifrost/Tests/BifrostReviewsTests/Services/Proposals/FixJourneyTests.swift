// The fixes that go with a submission (docs/behaviour/reviews.md, "A submission"), with
// real git: put together as one commit on the head, looked at, pushed once, and refused whenever
// it wouldn't be what you've seen. SubmitterTests has the submission around it.
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@MainActor
@Suite("the fixes of a submission", .timeLimit(.minutes(3)), .tags(.realProcess))
struct FixJourneyTests {
    // A world that holds these fixes, on a head with that text in the app's file.
    private func world(
        _ name: String, _ text: String? = nil, _ fixes: [Seed.Fix], signed: Bool = false
    ) async throws -> (ProposalWorld, [DraftFix]) {
        let seed = try await Seed.shared("fixes: \(name)") {
            try await .holding(
                from: try await .fresh(), files: text.map { [CIWorld.app: $0] } ?? [:], fixes)
        }
        let p = try await ProposalWorld(seed, signed: signed)
        return (p, try fixes.map { try #require(p.fix($0.id)) })
    }

    private static let eleven: Seed.Fix = (
        Card.shared, [CIWorld.test: CIWorld.lines("fixed")], CIWorld.message
    )
    private static func other(_ line: String, _ text: String) -> Seed.Fix {
        let lines = CIWorld.lines("feat").replacing(line + "\n", with: text + "\n")
        return (Card.lone, [CIWorld.test: lines], "fix: another line")
    }
    // Two fixes in one file.
    private func two(signed: Bool = false) async throws -> (ProposalWorld, [DraftFix]) {
        try await world("two", nil, [Self.eleven, Self.other("line 2", "line two")], signed: signed)
    }

    // They go as one commit on the head, once: a look finds nothing before the push and the same
    // commit after it. Then their cards go, as after an Apply, and doing that again changes
    // nothing.
    @Test func twoFixesGoAsOneCommit() async throws {
        let (p, fixes) = try await two()
        let made = try await p.put(fixes).get()
        #expect(made.draft == fixes && made.mayHold == nil && made.push.from == p.w.head)
        expectEqual(made.push.paths, [CIWorld.test])
        expectEqual(made.push.fixes.map(\.name), [CIWorld.message, "fix: another line"])
        expectEqual(made.push.fixes.map(\.paths), [[CIWorld.test], [CIWorld.test]])
        expectEqual(
            made.push.message,
            "\(CIWorld.message) and 1 more\n\n\(CIWorld.message)\n\nfix: another line")
        #expect(p.pushes == 0 && p.w.github.calls.isEmpty)

        #expect(await p.refusal(of: made.push) == nil)
        await #expect(throws: PushRefusal.unknown("")) {
            try await p.w.rounds.push(made.push, on: p.w.pr, sends: false)
        }
        expectEqual(p.pushes, 0)
        try await expectEqual(p.w.rounds.push(made.push, on: p.w.pr, sends: true), made.push.to)
        try await expectEqual(p.w.rounds.push(made.push, on: p.w.pr, sends: false), made.push.to)
        #expect(p.w.branch == made.push.to && p.pushes == 1)
        await expectEqual(p.landed("%P"), [p.w.head.hex])
        let text = CIWorld.lines("fixed").replacing("line 2\n", with: "line two\n")
        await expectEqual(p.text(CIWorld.test, in: made.push.to), text.trimmed())

        await p.w.rounds.landed(made.push, on: p.w.pr)
        let state = p.state
        await p.w.rounds.landed(made.push, on: p.w.pr)
        #expect(state.questions.isEmpty && state.heldCommits.isEmpty && p.state == state)
        expectEqual(Set(state.handled.keys.map(\.text)), [Card.shared, Card.lone])
        #expect(p.posts.isEmpty)
        await p.end()
    }

    // Both change the same line, so the second one is named and there's nothing to push.
    @Test func fixesThatDontFitTogetherSayWhichOne() async throws {
        let (p, fixes) = try await world(
            "clash", nil, [Self.eleven, Self.other("line eleven feat", "line 11b")])
        await expectEqual(
            p.put(fixes), .failure(.doesNotFit(fixes[1].id, "fix: another line")))
        // Alone it does.
        try await expectEqual(p.put([fixes[1]]).get().push.to, fixes[1].commit)
        expectEqual(p.pushes, 0)
        await p.end()
    }

    // Somebody settled the first fix's conversation a moment ago. The second one's is still open,
    // but that doesn't take the first along, also when the submission ticks both of them.
    @Test(arguments: [false, true])
    func eachFixIsCheckedByItself(ticked: Bool) async throws {
        let (p, fixes) = try await two()
        let made = try await p.put(fixes).get()
        let all = ticked ? Set(fixes.map(\.id)) : [], settled = RoundFailure.alreadyResolved
        #expect(await p.refusal(of: made.push, checked: all) == nil)
        p.resolve(Card.shared)
        let why = "\u{201c}\(CIWorld.message)\u{201d}: \(settled.message(for: .request))"
        await expectEqual(p.refusal(of: made.push, checked: all), why)
        await expectEqual(p.put(fixes), .failure(.gone(fixes[0].id)))
        expectEqual(p.pushes, 0)
        await p.end()
    }

    // One fix for two comments goes as long as one of them is open, whether the list looks at that
    // one itself or not. With both resolved nobody needs it.
    @Test func aFixForTwoCommentsNeedsOneOfThem() async throws {
        let p = try await ProposalWorld()
        let fix = try #require(p.fix(Card.shared)), second = try Rows.node(Card.sharedToo)
        p.resolve(Card.shared)
        var made = try await p.put([fix]).get()
        #expect(await p.refusal(of: made.push) == nil)
        #expect(await p.refusal(of: made.push, checked: [second]) == nil)
        // The first one's card is quiet now.
        expectEqual(p.card(Card.shared)?.isQuiet, true)
        made = try await p.put([fix]).get()
        p.resolve(Card.sharedToo)
        await expectEqual(
            p.refusal(of: made.push, checked: [second]),
            RoundFailure.alreadyResolved.message(for: .request))
        await expectEqual(p.put([fix]), .failure(.gone(fix.id)))
        await p.end()
    }

    // MARK: - Where git would put it

    private static func function(_ name: String, last: String = "return user") -> String {
        """
        func \(name) {
          let key = id
          let url = base + key
          log(url)
          let data = load(url)
          let user = decode(data)
          \(last)
        }

        """
    }
    private static let cached = function("fetchUser(id)", last: "return cached(user)")

    // The first fix renames the function and puts one like it below. Git puts the second fix in the
    // new one, and the heading only shows that when the function starts at the margin. So they
    // don't go together, nothing's lost, and each goes by itself.
    @Test(arguments: ["", "class Users {\n", "{\n"])
    func aFixThatWouldLandInACopyFromAnotherFixIsRefused(_ start: String) async throws {
        func file(_ functions: String...) -> String {
            let text = functions.joined(separator: "\n")
            if start.isEmpty { return text }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            return start + lines.map { $0.isEmpty ? "" : "  \($0)" }.joined(separator: "\n") + "}\n"
        }
        let copied = file(
            Self.function("fetchUserById(id)"), Self.function("fetchUserByName(id)"))
        let (p, fixes) = try await world(
            "copy \(start)", file(Self.function("fetchUser(id)")),
            [
                (Card.shared, [CIWorld.app: copied], "fix: by name"),
                (Card.lone, [CIWorld.app: file(Self.cached)], "fix: cache"),
            ])
        let before = p.state
        let refused = FixProblem.doesNotFit(fixes[1].id, "fix: cache")
        await expectEqual(p.put(fixes), .failure(refused))
        #expect(p.state == before && p.pushes == 0)
        for fix in fixes {
            let alone = try await p.put([fix]).get()
            #expect(alone.push.to == fix.commit && alone.draft == [fix])
        }
        // With the first one on the branch the second still doesn't go in the copy.
        let moved = await p.move([CIWorld.app: copied])
        await expectEqual(p.put([fixes[1]], on: moved), .failure(refused))
        expectEqual(p.state, before)
        await p.end()
    }

    // Fixes further apart in one file and one in another file go together, also when the first
    // moves the lines of the next one.
    @Test func fixesInOneFileAndInAnotherGoTogether() async throws {
        let (one, two) = (Self.function("one(id)"), Self.function("two(id)"))
        let longer = Self.function("one(id)", last: "log(user)\n  return user")
        let cached = Self.function("two(id)", last: "return cached(user)")
        let (p, fixes) = try await world(
            "apart", one + "\n" + two,
            [
                (Card.shared, [CIWorld.app: longer + "\n" + two], "fix: log"),
                (Card.lone, [CIWorld.app: one + "\n" + cached], "fix: cache"),
                (Card.workflow, ["c.txt": "other\n"], "fix: other"),
            ])
        let made = try await p.put(fixes).get()
        expectEqual(made.push.paths, [CIWorld.app, "c.txt"])
        await expectEqual(
            p.text(CIWorld.app, in: made.push.to), (longer + "\n" + cached).trimmed())
        await expectEqual(p.text("c.txt", in: made.push.to), "other")
        await p.end()
    }

    // The first fix changes the first line of a function, which is the heading Git gives the second
    // one's lines further down in it. That can't be told from another function, so they don't go
    // together.
    @Test func aFixUnderAChangedHeadingIsRefused() async throws {
        let (p, fixes) = try await world(
            "heading", Self.function("fetchUser(id)"),
            [
                (Card.shared, [CIWorld.app: Self.function("fetchUser(key)")], "fix: by key"),
                (Card.lone, [CIWorld.app: Self.cached], "fix: cache"),
            ])
        await expectEqual(p.put(fixes), .failure(.doesNotFit(fixes[1].id, "fix: cache")))
        await p.end()
    }

    // Somebody renamed the function and put a copy with another name below it. Git puts the fix in
    // the copy, so it's refused, also behind another fix.
    @Test func aFixThatLandsInACopyIsRefused() async throws {
        let (p, fixes) = try await world(
            "renamed", Self.function("fetchUser(id)"),
            [
                (Card.shared, ["c.txt": "other\n"], "fix: other"),
                (Card.lone, [CIWorld.app: Self.cached], "fix: cache"),
            ])
        let moved = await p.move([
            CIWorld.app: Self.function("fetchUserById(id)") + "\n"
                + Self.function("fetchUserByName(id)")
        ])
        for some in [fixes, [fixes[1]]] {
            await expectEqual(
                p.put(some, on: moved), .failure(.doesNotFit(fixes[1].id, "fix: cache")))
        }
        await p.end()
    }

    // MARK: - What you've seen is what goes

    // A fix counts as the one you saw as long as its patch is the same, on another head too. With
    // other contents, or without its card, you have to look again.
    @Test func aFixMadeAgainHasToBeSeenAgain() async throws {
        let p = try await ProposalWorld()
        let seen = try #require(p.held(Card.lone)), fix = try #require(p.fix(Card.lone))
        let moved = await p.move(["c.txt": "other\n"])
        let made = try await p.put([fix], on: moved).get()
        #expect(made.push.from == moved && made.push.to != seen.commit)

        // A round keeps its rebuilt commit in the card.
        let keeper = HeldChanges(git: p.w.repos.git)
        guard case .same(let rebuilt) = try await keeper.rebuild(seen, onto: moved, pr: p.w.pr)
        else {
            Issue.record("It didn't come out the same.")
            return await p.end()
        }
        await p.change(Card.lone) { $0.ask = .change(rebuilt) }
        let again = try await p.put([fix], on: moved).get()
        expectEqual(again.push.to, rebuilt.commit)

        let other = try await p.w.hold(
            (Card.lone, [CIWorld.app: "limit = 30\n"], "fix: a higher limit"), on: p.w.head)
        await p.change(Card.lone) { $0.ask = .change(other) }
        await expectEqual(p.put([fix]), .failure(.changed(fix.id, "fix: a higher limit")))
        // The list was made with the one from before.
        await expectEqual(p.refusal(of: again.push), ProposalTexts.fixesChanged)
        await p.change(Card.lone) { $0.answer = "Shorter." }
        await expectEqual(p.put([fix]), .failure(.gone(fix.id)))
        await p.end()
    }

    // What the page shows is the commit that goes: on the head it was made for, and made again on
    // another one. When it doesn't come out the same there, there's nothing to show.
    @Test func thePageHasTheCommitThatGoes() async throws {
        let p = try await ProposalWorld()
        let held = try #require(p.held(Card.shared))
        let reader = OpenPRReader(
            github: GitHubClient(access: p.w.github), repos: p.w.repos, files: p.w.store.files)
        func page(_ commit: CommitID) async throws -> Result<FixShown, FixProblem> {
            let head = PRHead(read: HeadRead(author: Rows.viewer, headRef: "feat", head: commit))
            return try await reader.fix(held, on: head, of: p.w.pr, by: p.w.rounds)
        }
        let first = try await page(p.w.head).get()
        #expect(first.push.to == held.commit && first.push.from == p.w.head)
        expectEqual(first.comparison.files.map(\.path), [CIWorld.test])
        let file = try #require(first.comparison.files.first)
        let diff = try await reader.reader(p.w.pr).diff(file, in: first.comparison)
        expectEqual(diff.line(11, .left), "line eleven feat")
        expectEqual(diff.line(11, .right), "line eleven fixed")

        let moved = await p.move(["c.txt": "other\n"])
        let again = try await page(moved).get()
        #expect(again.push.from == moved && again.push.to != held.commit)
        await expectEqual(
            p.w.ask(["rev-parse", "\(again.push.to.hex)^"], in: .clone), moved.hex)
        expectEqual(again.comparison.files, first.comparison.files)

        let taken = await p.move([CIWorld.test: CIWorld.lines("theirs")])
        try await expectEqual(page(taken), .failure(.doesNotFit(held.owner, CIWorld.message)))
        #expect(p.pushes == 0 && p.posts.isEmpty)
        await p.end()
    }

    // Another message gives the same change another commit. The card has it, the draft still takes
    // the fix for the one you've seen, and an Apply pushes it.
    @Test func aNewMessageIsTheOneThatGoes() async throws {
        let p = try await ProposalWorld()
        let held = try #require(p.held(Card.lone)), fix = try #require(p.fix(Card.lone))
        let long = String(repeating: "a", count: RequestResult.maxMessage + 1)
        await expectEqual(
            p.w.rounds.rewordFix(held.commit, to: long, on: p.w.pr), ProposalTexts.messageTooLong)
        expectEqual(p.held(Card.lone), held)

        let new = "fix: twice the limit\n\nAs the reviewer asked."
        #expect(await p.w.rounds.rewordFix(held.commit, to: new, on: p.w.pr) == nil)
        let now = try #require(p.held(Card.lone))
        #expect(now.message == new && now.commit != held.commit && now.base == held.base)
        await expectEqual(p.patch(now.base, now.commit), p.patch(held.base, held.commit))
        // The one from before isn't on a card any more.
        await expectEqual(
            p.w.rounds.rewordFix(held.commit, to: "fix: b", on: p.w.pr),
            ProposalTexts.notNow(.changed))
        let made = try await p.put([fix]).get()
        #expect(made.push.to == now.commit && made.push.message == new)
        expectEqual(p.pushes, 0)
        await expectEqual(p.click(Card.lone), .done(pushed: now.commit))
        await expectEqual(p.w.ask(["log", "-1", "--format=%B", "feat"]), new)
        await p.end()
    }

    // MARK: - The push

    // Someone pushed after the sheet was made, so nothing goes, and a look doesn't find it either.
    @Test(arguments: [false, true])
    func aPushBySomeoneElseStopsIt(signed: Bool) async throws {
        let (p, fixes) = try await two(signed: signed)
        let made = try await p.put([fixes[0]]).get()
        p.w.land(p.w.commits.person)
        for sends in [true, false] {
            await #expect(throws: PushRefusal.moved) {
                try await p.w.rounds.push(made.push, on: p.w.pr, sends: sends)
            }
        }
        #expect(p.w.branch == p.w.commits.person && p.pushes == 0 && p.posts.isEmpty)
        await p.end()
    }

    // With signed commits GitHub makes the commit, and a later look finds the same one.
    @Test func aSignedPushGivesTheCommitGitHubMade() async throws {
        let (p, fixes) = try await two(signed: true)
        let made = try await p.put([fixes[0]]).get()
        let signed = p.w.commits.signed
        try await expectEqual(p.w.rounds.push(made.push, on: p.w.pr, sends: true), signed)
        #expect(p.w.branch == signed && signed != made.push.to)
        try await expectEqual(p.w.rounds.push(made.push, on: p.w.pr, sends: false), signed)
        #expect(p.pushes == 1 && p.tries("git push") == 0)
        await p.end()
    }

    // What stands before an Apply stands before this push too: the workflow scope, a new comment in
    // a conversation the submission doesn't look at itself, other work on the PR, and the look for
    // something that shouldn't get out.
    @Test func whatStopsAnApplyStopsThePush() async throws {
        let p = try await ProposalWorld()
        let held = try await p.w.hold(
            (
                Card.workflow, [".github/workflows/ci.yml": "path: \(p.w.root)/x\n"], "ci: path"
            ), on: p.w.head)
        await p.change(Card.workflow) { $0.ask = .change(held) }
        let made = try await p.put([try #require(p.fix(Card.workflow))]).get()
        expectEqual(made.mayHold, .homePath)
        #expect(await p.refusal(of: made.push) == nil)

        p.w.rounds.lacksWorkflowScope = { true }
        await expectEqual(p.refusal(of: made.push), ProposalTexts.noWorkflowScope)
        p.w.rounds.lacksWorkflowScope = { false }

        p.say("Wait.", in: Card.workflow, by: "user-b", at: -5)
        #expect(await p.refusal(of: made.push, checked: [held.owner]) == nil)
        #expect(await p.refusal(of: made.push) != nil)
        // You've been told now.
        #expect(await p.refusal(of: made.push) == nil)

        let own = p.w.rounds.sideWork.hold(.ownRequest, on: p.w.pr)
        await expectEqual(p.refusal(of: made.push), ProposalTexts.notNow(.otherRuns))
        await own.end()
        #expect(p.pushes == 0 && p.posts.isEmpty)
        await p.end()
    }

    // While a submission isn't finished, the card of its fix says so and takes no click, and an
    // Apply sends nothing.
    @Test func aCardSaysItsFixIsInASubmission() async throws {
        let p = try await ProposalWorld()
        let (rounds, pr, head) = (p.w.rounds, p.w.pr, p.w.head)
        let fix = try #require(p.fix(Card.lone)), id = CardID.item(fix.id)
        let made = try await p.put([fix]).get()
        var draft = ReviewDraft()
        draft.include(fix)
        let list = try Submission.list(
            draft, nil, on: PRNow(key: pr, head: head, target: "main", tip: head),
            mergeBases: [head], account: Rows.viewer, isOwn: true, known: [], fixes: made,
            at: Rows.now, shows: { _ in true }
        ).get()
        #expect(await p.w.store.files.save(pr) { _ = $0.start(list) })

        let flow = p.flow(), card = try #require(flow.card(id))
        expectEqual(card.phase.text, ProposalTexts.notNow(.inSubmission))
        #expect(card.actions.isEmpty)
        await expectEqual(p.click(Card.lone), .notNow(.inSubmission))
        await expectEqual(rounds.rework(pr, item: fix.id, notes: "Shorter."), false)
        p.nothingWent()
        expectEqual(p.pushes, 0)
        // Back in the draft, it's an ordinary card again.
        #expect(await p.w.store.files.save(pr) { _ = $0.putBack() })
        expectEqual(flow.card(id)?.actions.contains(.handleMyself), true)
        await p.end()
    }
}

extension ProposalWorld {
    // The fix of a card, as a draft has it.
    fileprivate func fix(_ id: String) -> DraftFix? {
        held(id).map { DraftFix(id: $0.owner, commit: $0.commit) }
    }
    fileprivate func put(
        _ fixes: [DraftFix], on head: CommitID? = nil
    ) async -> Result<MadeFixes, FixProblem> {
        await w.rounds.putTogether(fixes, on: head ?? w.head, of: w.pr)
    }
    fileprivate func refusal(of push: SentPush, checked: Set<NodeID> = []) async -> String? {
        await w.rounds.refusal(of: push, on: w.pr, checked: checked, shown: [:])
    }
    // Somebody pushes, and the window's own read of the PR brings that into the clone.
    fileprivate func move(_ files: [String: String?]) async -> CommitID {
        let head = await push(files)
        let hub = "\(w.root)/sources/\(w.pr.repo.key).git"
        _ = await w.ask(["fetch", "-q", hub, "feat"], in: .clone)
        return head
    }
    fileprivate func text(_ path: String, in commit: CommitID) async -> String {
        await w.ask(["show", "\(commit.hex):\(path)"], in: .clone)
    }
}
