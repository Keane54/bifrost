import BifrostTestSupport
import Foundation
import Testing

// The rows of Overview: what each one says, what's in it once it's open, and when it isn't there
// (docs/behaviour/review-window.md, "The rows").
@testable import BifrostReviews
@testable import BifrostReviewsUI

struct OverviewRowTests {
    private typealias Merge = OverviewRow.Merge
    private static let now = Workspace.now

    private static func merge(
        _ needs: [MergeNeed], _ change: (inout Merge) -> Void = { _ in }
    ) -> OverviewRow {
        var known = Merge()
        (known.read, known.base, known.needs) = (.done, "main", needs)
        change(&known)
        return OverviewRow.merge(known)
    }

    private static func named(_ state: MergeNeed.State, _ text: String) -> MergeNeed {
        var need = MergeNeed(state, text, about: .checks)
        need.isNamed = true
        return need
    }

    private static func lines(_ row: OverviewRow) -> [String] { row.lines.map(\.text) }

    private static let passed = MergeNeed(.passed, "All required checks passed", about: .checks)
    private static let noConflicts = MergeNeed(.passed, "No conflicts")
    private static let approved = MergeNeed(.passed, "Approved", "By user-b", about: .approval)
    private static let running = MergeNeed(.running, "2 checks running", about: .checks)

    // MARK: - The merge

    @Test func whatBlocksIsInTheRowAndHasALine() throws {
        let talk = ReviewGoal.conversation(try #require(NodeID("T_1")))
        var optional = MergeNeed(
            .warning, "Lint failed", "Not required to merge", about: .checks, isOptional: true)
        optional.isNamed = true
        let row = Self.merge([
            Self.named(.failed, "Build failed"),
            MergeNeed(.failed, "Changes requested", "By user-b", about: .changes),
            Self.running, optional, Self.noConflicts,
        ]) { $0.changes = talk }
        #expect(row.name == "Merge blocked" && row.icon == .state(.failed) && row.opens)
        // What still runs isn't what blocks it, and has its line.
        expectEqual(row.summary, "Build failed, changes requested")
        expectEqual(
            Self.lines(row),
            [
                "Build failed", "Changes requested", "2 checks running",
                "Lint failed (optional), no conflicts",
            ])
        expectEqual(row.lines.map(\.goal), [.checks, talk, .checks, nil])
        // What's optional and what's met are in the grey one.
        expectEqual(row.lines.map { $0.icon == nil }, [false, false, false, true])
    }

    // Each of them has its own "optional", so nothing after a comma looks like it's about another.
    @Test func whatIsOptionalSaysSoBesideItsName() {
        var lint = MergeNeed(.warning, "lint failed", about: .checks, isOptional: true)
        lint.isNamed = true
        let row = Self.merge([
            Self.approved, lint,
            MergeNeed(.skipped, "1 check skipped", about: .checks, isOptional: true),
            MergeNeed(.running, "2 optional checks running", about: .checks, isOptional: true),
        ])
        expectEqual(
            Self.lines(row),
            [
                "lint failed (optional), 1 check skipped, 2 optional checks running, "
                    + "approved by user-b"
            ])
    }

    // The name of a check keeps its capital wherever it is.
    @Test func onlyTheFirstWordKeepsItsCapital() {
        let row = Self.merge([
            MergeNeed(.failed, "Changes requested", about: .changes),
            Self.named(.failed, "Build failed"), MergeNeed(.failed, "Conflicts with main"),
        ])
        expectEqual(row.summary, "Changes requested, Build failed, conflicts with main")
    }

    @Test func whatItWaitsForIsInTheRow() {
        let row = Self.merge([
            MergeNeed(.approval, "Needs approval", about: .approval), Self.running, Self.passed,
        ])
        #expect(row.name == "Waiting" && row.icon == .clock)
        expectEqual(row.summary, "Needs approval, 2 checks running")
    }

    // What GitHub hasn't said never looks like a yes or a no.
    @Test func whatIsNotKnownIsNeitherReadyNorBlocked() {
        let unknown = MergeNeed(.unknown, "Merge status unavailable")
        let row = Self.merge([unknown, Self.noConflicts])
        #expect(row.name == "Merge status" && row.icon == .state(.unknown))
        expectEqual(row.summary, "Merge status unavailable")
        // The list knows more, as merging is what it says comes next.
        expectEqual(
            Self.merge([unknown, Self.noConflicts]) { $0.isNext = true }.name, "Ready to merge")
        expectEqual(
            Self.merge([Self.running, unknown]) { $0.isNext = true }.name, "Waiting")
    }

    @Test func whatIsReadySaysWhoApprovedIt() {
        let row = Self.merge([Self.approved, Self.passed]) { $0.note = "Merge queue" }
        #expect(row.name == "Ready to merge" && row.icon == .state(.passed))
        expectEqual(row.summary, "Approved by user-b, merge queue")
        expectEqual(Self.lines(row), ["Approved by user-b, all required checks passed"])
        // Conversations don't stop it, but they aren't said to be optional either.
        let talk = MergeNeed(
            .warning, "2 open conversations", about: .conversations, isOptional: true)
        let open = Self.merge([talk, Self.passed]) { $0.talk = .comment("C_1") }
        expectEqual(open.name, "Ready to merge")
        expectEqual(Self.lines(open), ["2 open conversations", "All required checks passed"])
        #expect(open.lines[0].goal == .comment("C_1") && open.lines[0].icon == .talk)
    }

    @Test func behindLeadsToUpdateBranchWhenThatCanBeDone() {
        let behind = MergeNeed(.warning, "Behind main", about: .behind)
        var row = Self.merge([behind]) { $0.canUpdate = true }
        #expect(row.name == "Waiting" && row.summary == "Behind main")
        #expect(row.lines.map(\.goal) == [.updateBranch] && row.lines[0].detail == nil)
        row = Self.merge([behind]) { $0.hold = "The branch is in a fork." }
        #expect(row.lines[0].goal == nil && row.lines[0].detail == "The branch is in a fork")
        // It's also offered where the target doesn't ask for it.
        row = Self.merge([Self.passed]) { $0.canUpdate = true }
        #expect(row.name == "Ready to merge" && Self.lines(row)[0] == "Behind main")
        #expect(
            row.lines[0].goal == .updateBranch && row.lines[0].detail == "Not required to merge")
    }

    // An update that failed is in the row and in a line that leads to another try. One that went
    // well only fills the time until GitHub knows more.
    @Test func whatBecameOfAnUpdateIsThere() {
        let behind = MergeNeed(.warning, "Behind main", about: .behind)
        var row = Self.merge([behind]) {
            $0.update = .init(.warning, "GitHub didn\u{2019}t accept the update.")
            $0.canUpdate = true
        }
        expectEqual(row.summary, "GitHub didn\u{2019}t accept the update, behind main")
        expectEqual(row.lines[0].goal, .updateBranch)
        row = Self.merge([behind]) { $0.update = .init(.running, "Updating\u{2026}") }
        expectEqual(row.summary, "Updating, behind main")
        row = Self.merge([]) { $0.update = .init(.passed, "Branch updated.") }
        #expect(row.summary == "Branch updated" && row.name == "Merge status")
        row = Self.merge([Self.approved]) { $0.update = .init(.passed, "Branch updated.") }
        expectEqual(row.summary, "Approved by user-b")
        expectEqual(Self.lines(row), ["Approved by user-b, branch updated"])
    }

    @Test func whatBecameOfAMergeIsThere() {
        let failed = [Self.named(.failed, "Build failed")]
        var row = Self.merge(failed) { $0.outcome = .refused("The branch has changed.") }
        #expect(row.name == "Not merged" && row.summary == "The branch has changed.")
        expectEqual(Self.lines(row), ["The branch has changed.", "Build failed"])
        // Nobody knows, so it doesn't say that it failed.
        row = Self.merge(failed) { $0.outcome = .inDoubt("Merge not confirmed") }
        #expect(row.name == "Merge not confirmed" && row.icon == .state(.warning))
        row = Self.merge(failed) { $0.outcome = .merging }
        #expect(row.name == "Merging" && row.summary == "Into main")
        row = Self.merge([]) { $0.outcome = .merged(into: "main") }
        #expect(row.name == "Merged" && row.summary == "Into main" && !row.opens)
        row = Self.merge([]) {
            $0.outcome = .merged(into: "main")
            $0.hasNext = true
        }
        #expect(row.opens && row.lines.map(\.goal) == [.next])
    }

    @Test func oneThatIsOverSaysSoWithoutAChevron() {
        var row = Self.merge([]) { $0.state = .merged }
        #expect(row.name == "Merged" && row.icon == .badge(.merged) && !row.opens)
        row = Self.merge([]) { $0.state = .closed }
        #expect(row.name == "Closed" && row.icon == .badge(.closed) && !row.opens)
    }

    @Test func aDraftSaysSoWithWhatIsLeft() {
        let draft = MergeNeed(.warning, "Still a draft", about: .draft)
        var row = Self.merge([draft, Self.running]) {
            $0.isDraft = true
            $0.draftNote = "Asks user-b."
        }
        #expect(row.name == "Draft" && row.icon == .badge(.draft))
        expectEqual(row.summary, "2 checks running")
        expectEqual(Self.lines(row), ["2 checks running", "Asks user-b"])
        row = Self.merge([draft]) {
            $0.isDraft = true
            $0.draftMessage = "GitHub didn\u{2019}t accept it."
        }
        expectEqual(row.summary, "GitHub didn\u{2019}t accept it")
        expectEqual(Self.lines(row), ["GitHub didn\u{2019}t accept it"])
        // It's ready for review now, and what GitHub said before that is old.
        row = Self.merge([draft])
        #expect(row.name == "Merge status" && row.summary == "Loading")
    }

    // The row is there from the start. One that couldn't be read opens, as that's where you try
    // again, and what was read before stays with its time.
    @Test func theRowIsThereBeforeGitHubAnswers() {
        var row = OverviewRow.merge(Merge())
        #expect(row.name == "Merge status" && row.summary == "Loading" && !row.opens)
        row = Self.merge([]) { $0.read = .failed }
        #expect(row.summary == "Unavailable" && row.opens && row.lines.isEmpty)
        row = Self.merge([Self.passed]) { $0.from = "From 14:02" }
        #expect(row.name == "Ready to merge" && row.from == "From 14:02")
    }

    // MARK: - The commits

    private static func commits(_ known: OverviewRow.Commits.Known) -> OverviewRow? {
        OverviewRow.commits(OverviewRow.Commits(known, now: now))
    }

    @Test func theCommitsSayHowManyAndHowOld() throws {
        let three = try Workspace.newCommits(["One", "Two", "Three"])
        var row = try #require(Self.commits(.all(three)))
        #expect(row.name == "3 new commits" && row.summary == "2h" && row.opens)
        row = try #require(Self.commits(.all(try Workspace.newCommits(["One"]))))
        expectEqual(row.name, "1 new commit")
        let other = try Workspace.newCommits(["One"], isReplaced: true)
        expectEqual(Self.commits(.all(other))?.name, "Commits replaced")
        expectEqual(CommitText.replaced, "Commits replaced by a force push")
    }

    @Test func theCommitsAreOnlyThereWhenThereAreSome() {
        expectEqual(Self.commits(.none), nil)
        expectEqual(Self.commits(.loading)?.summary, "Loading")
        // It's up by then, and it leads nowhere.
        let gone = Self.commits(.gone)
        #expect(gone?.summary == "None" && gone?.goal == nil && gone?.opens == false)
        // Files says why, so that's where it leads.
        let failed = Self.commits(.failed)
        #expect(failed?.summary == "Unavailable" && failed?.goal == .sinceReview)
        #expect(failed?.opens == false)
    }

    // MARK: - The replies

    private static func reply(
        _ id: String, _ author: String, isAnswer: Bool = true
    ) -> OverviewRow.Reply {
        OverviewRow.Reply(
            id: id, author: author, isAnswer: isAnswer, at: now, typed: "Why?", goal: .comment(id))
    }

    private static func replies(
        _ all: [OverviewRow.Reply]?, listed: String? = nil
    ) -> OverviewRow? {
        var known = OverviewRow.Replies()
        (known.all, known.listed) = (all, listed)
        return OverviewRow.replies(known)
    }

    @Test func theRepliesSayHowManyAndFromWhom() throws {
        var all = [Self.reply("1", "user-b")]
        var row = try #require(Self.replies(all))
        #expect(row.name == "1 new reply" && row.summary == "From user-b" && row.opens)
        all += [Self.reply("2", "user-c"), Self.reply("3", "user-b")]
        row = try #require(Self.replies(all))
        #expect(row.name == "3 new replies" && row.summary == "From user-b and user-c")
        // One of them is no answer to you.
        all.append(Self.reply("4", "user-d", isAnswer: false))
        row = try #require(Self.replies(all))
        #expect(row.name == "4 new comments" && row.summary == "From user-b and 2 others")
        expectEqual(Self.replies([]), nil)
    }

    @Test func repliesThatCouldNotBeReadAgainSayWhenTheyAreFrom() {
        var known = OverviewRow.Replies()
        (known.all, known.from) = ([Self.reply("1", "user-b")], "From 14:02")
        expectEqual(OverviewRow.replies(known)?.from, "From 14:02")
    }

    // The list knows of something this page couldn't read. It leads to GitHub until it could.
    @Test func whatOnlyTheListKnowsOfIsThere() {
        var row = Self.replies(nil, listed: "user-b replied")
        #expect(row?.name == "New reply" && row?.summary == "user-b replied")
        #expect(row?.goal == .github && row?.opens == false)
        row = Self.replies(nil, listed: "user-b commented")
        expectEqual(row?.name, "New comment")
        row = Self.replies([Self.reply("1", "user-c")], listed: "user-b replied")
        #expect(row?.name == "1 new reply" && row?.lines.map(\.goal) == [.github])
    }

    // MARK: - The agent

    @MainActor
    private static func work(
        _ state: RowState, _ change: (inout AgentWork.Known) -> Void = { _ in }
    ) throws -> AgentWork {
        var known = AgentWork.Known(now: now)
        known.facts = AgentFacts(row: try AgentWorkTests.row(state), session: nil, since: nil)
        change(&known)
        return try #require(AgentWork.make(known))
    }

    @MainActor
    @Test func theAgentHasARowWhileItNeedsNothing() throws {
        var row = OverviewRow.huginn(.init(work: try Self.work(.toReview(.queued))))
        #expect(row?.name == "Huginn" && row?.summary == "Queued" && row?.goal == .findings)
        // It's stopped by the checks, so there's nothing to press on a card.
        row = OverviewRow.huginn(
            .init(
                work: try Self.work(.toReview(.waitingForYou)) {
                    $0.facts.row?.reviewable = false
                    $0.facts.row?.isStoppedByChecks = true
                }))
        expectEqual(row?.summary, "Waiting for checks")
        #expect(OverviewRow.huginn(.init(work: nil)) == nil)
    }

    @MainActor
    @Test func theAgentsRowHasWhatItFound() throws {
        var known = OverviewRow.Huginn(
            work: try Self.work(.toReview(.reviewed)) {
                $0.run = try? AgentWorkTests.run("a", findings: 2)
                $0.findings = 2
            })
        (known.verdict, known.findings, known.hadFindings) = (.requestChanges, 2, true)
        expectEqual(OverviewRow.huginn(known)?.summary, "Request changes, 2 findings")
        known.findings = 0
        expectEqual(OverviewRow.huginn(known)?.summary, "Request changes, findings checked")
    }

    // The conflicts are in the first row, and what people said has a row and a line of its own.
    @MainActor
    @Test func whatTheOtherRowsSayIsNoStateOfTheAgent() throws {
        let conflicts = try Self.work(.mine(.comments, .conflicts(nil))) {
            $0.facts.row?.resolvable = true
            $0.conflicts = "Conflicts with main"
        }
        let comments = try Self.work(.mine(.comments, .waiting)) { $0.facts.row?.waiting = 2 }
        expectEqual([conflicts.title, comments.title], ["Conflicts with main", "2 comments"])
        for work in [conflicts, comments] {
            #expect(OverviewRow.huginn(.init(work: work)) == nil, "\(work.title)")
        }
    }

    // What needs you is on the card, and it's never said twice.
    @MainActor
    @Test(arguments: [
        RowState.toReview(.waitingForYou), .toReview(.failed("No")), .toReview(.trustNeeded),
        .mine(.comments, .proposals(proposals: 2, questions: 0)), .mine(.comments, .error("No")),
    ])
    func theAgentHasNoRowWhileItsCardIsThere(_ state: RowState) throws {
        #expect(OverviewRow.huginn(.init(work: try Self.work(state))) == nil)
    }

    // MARK: - All of them

    // A click has to land where it was aimed, so the comparison that comes later never adds one or
    // takes one away.
    @MainActor
    @Test func theyAreInTheSameOrderWhateverTheCommitsSay() throws {
        let huginn = OverviewRow.Huginn(work: try Self.work(.toReview(.queued)))
        func kinds(
            _ commits: OverviewRow.Commits.Known, _ replies: [OverviewRow.Reply]?
        ) -> [OverviewRow.Kind] {
            var said = OverviewRow.Replies()
            said.all = replies
            return OverviewRow.all(
                Merge(), OverviewRow.Commits(commits, now: Self.now), said, huginn: huginn
            ).map(\.kind)
        }
        expectEqual(kinds(.none, []), [.merge, .huginn])
        let all: [OverviewRow.Commits.Known] = [
            .loading, .failed, .gone, .all(try Workspace.newCommits(["One"])),
        ]
        for commits in all {
            expectEqual(
                kinds(commits, [Self.reply("1", "user-b")]),
                [.merge, .commits, .replies, .huginn])
        }
    }
}
