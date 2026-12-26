import BifrostTestSupport
import Foundation
import Testing

// What the bar and Overview say about the agent, and what they offer
// (docs/behaviour/review-window.md, "The agent's work").
@testable import BifrostReviews
@testable import BifrostReviewsUI

@MainActor
struct AgentWorkTests {
    private static let now = Workspace.now

    static func row(
        _ state: RowState, id: PRKey? = nil, waiting: Int = 0, copilot: Int = 0,
        _ change: (inout ReviewRow) -> Void = { _ in }
    ) throws -> ReviewRow {
        var row = ReviewRow(
            id: try id ?? Workspace.key(1), state: state, repo: "repo", title: "A",
            status: RowLabel(text: "", tone: .dim, tip: nil), reviewable: isFree(state),
            waiting: waiting, laterCopilot: copilot)
        change(&row)
        return row
    }

    private static func isFree(_ state: RowState) -> Bool {
        switch state {
        case .toReview(.queued), .toReview(.trustNeeded), .toReview(.reviewing): false
        case .toReview: true
        default: false
        }
    }

    static func run(_ letter: Character, findings: Int) throws -> ReviewRun {
        let all = (0..<findings).map {
            Finding(kind: .minor, place: nil, body: "Finding \($0)", onDiff: false)
        }
        return ReviewRun(
            ReviewOutcome(
                recommendation: .requestChanges, reason: "it loses a row", note: "", summary: "",
                findings: all),
            id: "run", commit: try commit(letter), at: now, diff: "", base: nil)
    }

    private static func commit(_ letter: Character) throws -> CommitID {
        try #require(CommitID(String(repeating: letter, count: 40)))
    }

    private func known(
        _ row: ReviewRow?, session: AgentFacts.Session? = nil, minutes: Double? = nil
    ) -> AgentWork.Known {
        var known = AgentWork.Known(now: Self.now)
        known.facts = AgentFacts(
            row: row, session: session,
            since: minutes.map { Self.now.addingTimeInterval(-60 * $0) })
        known.canOpenSession = session != nil
        known.canAnswer = true
        return known
    }

    private func names(_ work: AgentWork) -> [String] {
        work.buttons.map { AgentText.button($0, work.naming) }
    }

    private func menu(_ work: AgentWork) -> [String] {
        work.menu.joined().map { AgentText.menu($0, work) }
    }

    // The ones that aren't grey.
    private func active(_ work: AgentWork) -> [String] {
        work.menu.joined().filter(work.acts).map { AgentText.menu($0, work) }
    }

    // MARK: - Somebody else's

    @Test func nobodyHasAskedForAReview() throws {
        var known = known(try Self.row(.toReview(.waitingForYou)))
        var work = try #require(AgentWork.make(known))
        #expect(work.title == "Huginn review" && work.label == "Review with Huginn" && work.isQuiet)
        expectEqual(work.line, "Carries out the review in a separate worktree.")
        #expect(names(work) == ["Start review"] && active(work) == ["Review with Huginn"])
        // The panel's menu has no Review while the checks fail, and the button says why.
        known.facts.row?.reviewable = false
        known.facts.row?.isStoppedByChecks = true
        work = try #require(AgentWork.make(known))
        #expect(!work.acts(.item(.review)) && work.whyOff == work.line)
        expectEqual(work.line, "Huginn can review this once required checks have passed.")
        // One you've reviewed can't be reviewed by the agent any more.
        known.facts.row = try Self.row(.reviewed(.approve))
        #expect(AgentWork.make(known) == nil)
    }

    @Test func aReviewThatWaits() throws {
        var known = known(try Self.row(.toReview(.queued)))
        known.facts.others = 3
        var work = try #require(AgentWork.make(known))
        expectEqual(work.title, "Waiting for a review slot")
        #expect(work.line == "3 reviews are already running." && work.isMenu)
        expectEqual(names(work), ["Cancel"])
        known.facts.others = 0
        #expect(AgentWork.make(known)?.line == nil)
        // It has nothing to do with a slot then.
        known.facts.isHeldUp = true
        work = try #require(AgentWork.make(known))
        #expect(work.title == "Waiting" && work.label == "Waiting")
        work = try #require(AgentWork.make(self.known(try Self.row(.toReview(.trustNeeded)))))
        #expect(work.title == "Requires trust" && names(work) == ["Cancel"] && work.isMenu)
        // With a main window to do it in, that's what a click is for.
        for state in [RowState.toReview(.trustNeeded), .mine(.comments, .trustNeeded)] {
            var known = self.known(try Self.row(state))
            known.canTrust = true
            work = try #require(AgentWork.make(known))
            #expect(names(work) == ["Trust", "Cancel"] && !work.isMenu && work.acts(.trust))
            expectEqual(work.line, "Trust this repository to start.")
        }
    }

    @Test func aReviewThatRuns() throws {
        let row = try Self.row(.toReview(.reviewing))
        var work = try #require(AgentWork.make(known(row, session: .open, minutes: 3.4)))
        #expect(work.line == "3 minutes elapsed" && work.label == "Reviewing, 3m")
        #expect(names(work) == ["Open session", "Stop"] && !work.isMenu)
        // Nothing to stop or to open yet, and never a Stop as the only thing a click could do.
        work = try #require(AgentWork.make(known(row, minutes: 0)))
        #expect(work.line == "Just started" && work.label == "Reviewing")
        #expect(work.buttons.isEmpty && !work.hasMenu)
        work = try #require(AgentWork.make(known(row, session: .needsYou, minutes: 3)))
        #expect(work.title == "Question" && work.label == "Question")
        var updating = known(row, session: .open, minutes: 1)
        updating.facts.isUpdating = true
        work = try #require(AgentWork.make(updating))
        #expect(work.title == "Updating findings" && work.label == "Updating, 1m")
        var closed = known(row, session: .open, minutes: 3)
        closed.canOpenSession = false
        work = try #require(AgentWork.make(closed))
        #expect(names(work) == ["Stop"] && work.isMenu)
    }

    @Test func aReviewThatIsDone() throws {
        var known = known(try Self.row(.toReview(.draftReady)), session: .open)
        known.run = try Self.run("a", findings: 3)
        known.findings = 3
        known.head = try Self.commit("a")
        var work = try #require(AgentWork.make(known))
        expectEqual(work.title, "Suggests: Request changes")
        expectEqual(work.line, "It loses a row. 3 findings to check.")
        #expect(work.label == "3 findings" && work.short == "3")
        expectEqual(names(work), ["View findings", "Open session", "Review again"])
        // The same list as ever, without the findings the button is about.
        expectEqual(menu(work), ["Review again", "Open session", "Stop session"])
        expectEqual(active(work), menu(work))
        known.findings = 0
        work = try #require(AgentWork.make(known))
        expectEqual(work.line, "It loses a row. All findings checked.")
        #expect(work.label == "Reviewed" && work.isQuiet)
        known.run = try Self.run("a", findings: 0)
        expectEqual(AgentWork.make(known)?.line, "It loses a row. No findings.")

        known.head = try Self.commit("c")
        work = try #require(AgentWork.make(known))
        #expect(work.title == "New commits since last review" && work.label == "Review again")
        expectEqual(work.line, "Latest commits not reviewed.")
        expectEqual(names(work), ["Review again", "View findings", "Open session"])
        known.newCommits = 2
        // Findings that have been updated are still about the commit the agent read.
        known.facts.update = FindingsUpdate(canStart: true)
        expectEqual(
            AgentWork.make(known)?.line,
            "Latest 2 commits not reviewed.")
    }

    // Review stays there with the reason, and a click in the bar still does what it can.
    @Test func whyThereIsNoOtherReview() throws {
        let checks = "Huginn can review this once required checks have passed."
        func work(_ state: RowState, hasRun: Bool = false) throws -> AgentWork {
            var known = known(
                try Self.row(state) {
                    ($0.reviewable, $0.isStoppedByChecks) = (false, state != .reviewed(.comment))
                })
            known.run = hasRun ? try Self.run("a", findings: 1) : nil
            known.head = try Self.commit("c")
            return try #require(AgentWork.make(known))
        }
        var last = try work(.toReview(.newCommits))
        #expect(names(last) == ["Review again"] && !last.acts(.item(.review)))
        #expect(last.whyOff == checks && last.trouble == checks)
        last = try work(.toReview(.draftReady), hasRun: true)
        #expect(names(last) == ["View findings", "Review again"] && last.acts(.findings))
        last = try work(.toReview(.failed("It ran out of time.")))
        #expect(last.line == "It ran out of time." && last.trouble == checks)
        #expect(names(last) == ["Review again"] && !last.acts(.item(.review)))
        // Nobody has asked you since your review.
        last = try work(.reviewed(.comment), hasRun: true)
        expectEqual(last.trouble, "Huginn can review this again once a review is requested.")
        #expect(names(last) == ["View findings", "Review again"] && !last.acts(.item(.review)))
    }

    // You've gone on talking to it after the round.
    @Test func aSessionThatWaitsForYouComesFirst() throws {
        var known = known(try Self.row(.toReview(.draftReady)), session: .needsYou)
        known.run = try Self.run("a", findings: 3)
        known.findings = 3
        known.head = try Self.commit("a")
        var work = try #require(AgentWork.make(known))
        #expect(work.title == "Question" && work.icon == .needsYou && !work.isQuiet)
        #expect(names(work) == ["Open session", "View findings"] && work.says.isEmpty)
        #expect(active(work).contains("Review again") && !work.naming.isWorking)
        known.facts.row = try Self.row(.reviewed(.comment))
        expectEqual(AgentWork.make(known)?.title, "Question")
        let failed = try Self.row(.mine(.comments, .error("No")))
        work = try #require(AgentWork.make(self.known(failed, session: .needsYou)))
        #expect(work.title == "Question" && work.trouble == "No")
        // With nowhere to open it, the button has the menu.
        known.canOpenSession = false
        #expect(AgentWork.make(known)?.isMenu == true)
    }

    @Test func aReviewThatFailed() throws {
        var work = try #require(
            AgentWork.make(known(try Self.row(.toReview(.failed("It ran out of time."))))))
        #expect(work.title == "Review failed" && work.line == "It ran out of time.")
        #expect(work.label == "Try again" && names(work) == ["Try again"])
        work = try #require(AgentWork.make(known(try Self.row(.toReview(.failed(""))))))
        expectEqual(work.line, "Huginn was unable to complete the review.")
        // The same again can't help, so it's another review.
        work = try #require(
            AgentWork.make(
                known(try Self.row(.toReview(.failed("No"))) { $0.next = .afterChange })))
        expectEqual(work.label, "Review again")
        // It stopped to ask. A click on "Question" must not start another one.
        let asked = RoundFailure.blocked.message(for: .review)
        work = try #require(AgentWork.make(known(try Self.row(.toReview(.failed(asked))))))
        #expect(work.title == AgentText.question && work.line == AgentText.asked && work.isMenu)
        expectEqual(names(work), ["Try again"])
    }

    // MARK: - Your own

    @Test func commentsForTheAgent() throws {
        var row = try Self.row(.mine(.comments, .waiting), waiting: 2, copilot: 3)
        row.waitingFrom = ["user-b", "user-c"]
        row.waitingAt = Self.now.addingTimeInterval(-250)
        var work = try #require(AgentWork.make(known(row)))
        #expect(work.title == "2 comments" && work.label == "Address 2 comments")
        expectEqual(work.line, "From user-b and user-c, 4 minutes ago.")
        expectEqual(names(work), ["Address with Huginn"])
        expectEqual(active(work), ["Address comments", "Address Copilot comments"])
        row.waiting = 0
        work = try #require(AgentWork.make(known(row)))
        #expect(work.title == "3 comments" && work.buttons == [.item(.handleCopilot)])
        row.laterCopilot = 0
        #expect(AgentWork.make(known(row)) == nil)
        // There's always a way to its session.
        work = try #require(AgentWork.make(known(row, session: .open)))
        #expect(work.title == "Huginn session" && names(work) == ["Open session"])
    }

    @Test func whatTheAgentAsksAndFixes() throws {
        var known = known(
            try Self.row(.mine(.comments, .proposals(proposals: 0, questions: 1))) {
                $0.questions = 1
            })
        known.question = "Should the basket stay?"
        var work = try #require(AgentWork.make(known))
        expectEqual(work.title, "1 question")
        #expect(work.line == "Should the basket stay?" && names(work) == ["Answer"])
        known.facts.row?.state = .mine(.comments, .proposals(proposals: 1, questions: 3))
        work = try #require(AgentWork.make(known))
        #expect(work.title == "3 questions" && work.line == nil && work.trouble == nil)
        // Why the last round failed isn't lost behind a question.
        known.facts.row?.state = .mine(
            .comments, .proposals(proposals: 0, questions: 1, reason: "Stopped."))
        work = try #require(AgentWork.make(known))
        #expect(work.line == "Should the basket stay?" && work.trouble == "Stopped.")
        known.facts.row?.state = .mine(.comments, .proposals(proposals: 1, questions: 3))
        work = try #require(AgentWork.make(known))
        #expect(names(work) == ["Answer", "Review fix"] && !work.says.contains(.fixes))
        known.facts.row?.state = .mine(.comments, .proposals(proposals: 2, questions: 0))
        work = try #require(AgentWork.make(known))
        #expect(work.title == "2 fixes ready" && names(work) == ["Review fixes"])
        expectEqual(work.line, "Review the fixes before pushing them.")
        expectEqual(work.says, [.fixes])
        // A reply and a ticket edit aren't fixes, and each has its own button.
        known.facts.row?.replies = 1
        work = try #require(AgentWork.make(known))
        #expect(work.title == "1 fix and 1 reply ready" && work.label == "2 to review")
        expectEqual(work.line, "Review each one before you apply it.")
        expectEqual(names(work), ["Review fix", "Review reply"])
        #expect(work.says == [.fixes, .replies] && work.icon == .fix)
        known.facts.row?.replies = 2
        work = try #require(AgentWork.make(known))
        #expect(work.title == "2 replies ready" && work.label == work.title)
        expectEqual(work.line, "Review the replies before posting them.")
        #expect(names(work) == ["Review replies"] && work.says == [.replies])
        known.facts.row?.replies = 0
        known.facts.row?.ticketEdits = 2
        work = try #require(AgentWork.make(known))
        #expect(work.title == "2 ticket edits ready" && names(work) == ["Review ticket edits"])
        known.facts.row?.replies = 1
        known.facts.row?.ticketEdits = 1
        expectEqual(AgentWork.make(known)?.icon, .reply)
        known.facts.row?.state = .mine(.comments, .proposals(proposals: 1, questions: 0))
        known.facts.row?.replies = 0
        expectEqual(AgentWork.make(known)?.title, "Ticket edit ready")
        known.facts.row?.ticketEdits = 0
        known.facts.row?.replies = 1
        work = try #require(AgentWork.make(known))
        #expect(work.title == "Reply ready" && names(work) == ["Review reply"])
        known.facts.row?.replies = 0
        known.facts.row?.state = .mine(.comments, .proposals(proposals: 2, questions: 0))
        // One of the two is something to pick from, which is a question.
        known.facts.row?.choices = 1
        work = try #require(AgentWork.make(known))
        expectEqual(work.title, "1 question")
        expectEqual(names(work), ["Answer", "Review fix"])
        known.facts.row?.choices = 2
        expectEqual(AgentWork.make(known).map(names), ["Answer"])
        // Once it's answered there's nothing left to press.
        known.canAnswer = false
        expectEqual(AgentWork.make(known)?.isMenu, true)
    }

    @Test func conflicts() throws {
        var known = known(try Self.row(.mine(.comments, .conflicts(nil))) { $0.resolvable = true })
        known.conflicts = "Conflicts with main"
        var work = try #require(AgentWork.make(known))
        #expect(work.title == "Conflicts with main" && work.label == "Resolve conflicts")
        expectEqual(work.line, "Huginn can resolve this for you to review.")
        expectEqual(names(work), ["Resolve conflicts"])
        // With that setting on you don't see it first.
        known.facts.pushesMerges = true
        expectEqual(AgentWork.make(known)?.line, "Huginn can resolve this and push the merge.")
        expectEqual(AgentText.conflictLine(["a/b.ts"], "So."), "In `b.ts`. So.")
        expectEqual(AgentText.conflictLine(["a", "b", "c"], "So."), "In 3 files. So.")
        known.facts.row = try Self.row(.mine(.comments, .mergeReady(nil)))
        work = try #require(AgentWork.make(known))
        #expect(work.title == "Conflicts resolved" && names(work) == ["View merge"])
    }

    @Test func whatStopsTheAgentOnYourOwn() throws {
        func work(_ state: ClaudeState, _ session: AgentFacts.Session? = nil) throws -> AgentWork {
            try #require(
                AgentWork.make(
                    known(
                        try Self.row(.mine(.comments, state)) { $0.unsavedFiles = 3 },
                        session: session, minutes: 1)))
        }
        try expectEqual(work(.fixing(2), .open).label, "Addressing, 1m")
        try expectEqual(work(.fixing(2)).title, "Addressing 2 comments")
        try expectEqual(work(.queued).title, "Waiting for a session slot")
        try expectEqual(work(.cloning).title, "Copying the repository")
        try expectEqual(names(work(.error("No"))), ["Try again"])
        try expectEqual(work(.unpushedCI).line, "Changes in 3 files aren\u{2019}t on GitHub yet.")
        // A click on the button opens the session, or else the menu.
        try expectEqual(work(.waitsForYou("Look."), .open).buttons.first, .item(.openSession))
        #expect(try work(.waitsForYou("Look.")).isMenu)
        try expectEqual(names(work(.waitsForYou("Look."))), ["Check again"])
    }

    // What's ready is in Overview, however much there is of it, so the menu never grows with it.
    @Test func theMenuIsAlwaysTheSameList() throws {
        let list = ["Address comments", "Resolve conflicts", "Open session", "Stop session"]
        let state = ClaudeState.proposals(proposals: 9, questions: 2)
        var known = known(
            try Self.row(.mine(.comments, state), waiting: 8) {
                ($0.replies, $0.ticketEdits, $0.resolvable) = (4, 3, true)
            }, session: .open)
        var work = try #require(AgentWork.make(known))
        expectEqual(menu(work), list)
        expectEqual(active(work), ["Address comments", "Resolve conflicts", "Open session"])
        known.facts.row = try Self.row(.mine(.comments, .fixing(2)))
        work = try #require(AgentWork.make(known))
        #expect(menu(work) == list && active(work) == ["Open session", "Stop session"])
        #expect(!work.acts(.item(.handleNow)) && work.hasMenu)
        // Cancel is in the place of Stop while there's nothing to stop yet.
        known = self.known(try Self.row(.mine(.comments, .queued)))
        work = try #require(AgentWork.make(known))
        #expect(menu(work) == list.dropLast() + ["Cancel"] && active(work) == ["Cancel"])
        // It looks again at what stopped the last round, which isn't about comments.
        work = try #require(
            AgentWork.make(self.known(try Self.row(.mine(.comments, .waitsForYou("Look."))))))
        expectEqual(active(work), ["Check again"])
        // Try again has no place of its own in the list, and the strip doesn't have it here.
        known.facts.row = try Self.row(
            .mine(.comments, .proposals(proposals: 1, questions: 0, reason: "Stopped."))
        ) { $0.unsentUpdates = true }
        work = try #require(AgentWork.make(known))
        #expect(names(work) == ["Review fix"] && active(work).contains("Try again"))
        let failed = try #require(
            AgentWork.make(self.known(try Self.row(.toReview(.failed("No"))))))
        expectEqual(menu(failed), ["Review again", "Open session", "Stop session"])
    }

    // MARK: - A build without an agent

    @Test func aBuildThatStartsNoAgentSaysSo() throws {
        var known = known(try Self.row(.toReview(.waitingForYou)))
        known.readsOnly = true
        var work = try #require(AgentWork.make(known))
        #expect(!work.acts(.item(.review)) && work.line == "Huginn is off in this version.")
        // What there is to read is still there.
        known.run = try Self.run("a", findings: 1)
        known.findings = 1
        work = try #require(AgentWork.make(known))
        #expect(work.acts(.findings) && !work.acts(.item(.review)))
        expectEqual(work.line, "It loses a row. 1 finding to check.")
    }

    // MARK: - Said once

    // The strip knows them by their words, so these have to be the ones of the queue.
    @Test(arguments: [
        ToReviewState.failed("No"), .trustNeeded, .newCommits, .reviewed, .draftReady,
    ])
    func whatTheStripSaysIsNoPoint(_ state: ToReviewState) throws {
        try expectNoPoint(toReview: [try Self.row(.toReview(state))], mine: [])
    }

    @Test(arguments: [
        ClaudeState.proposals(proposals: 2, questions: 0), .proposals(proposals: 0, questions: 1),
        .waitsForYou("Look."), .unpushedChanges, .askAgain, .error("No"), .trustNeeded,
    ])
    func whatTheStripSaysOfYoursIsNoPoint(_ state: ClaudeState) throws {
        try expectNoPoint(toReview: [], mine: [try Self.row(.mine(.comments, state))])
    }

    private func expectNoPoint(toReview: [ReviewRow], mine: [ReviewRow]) throws {
        let row = try #require((toReview + mine).first)
        let pull = PullRequest(
            key: row.id, title: "A", author: "user-b", isDraft: false, additions: 1,
            deletions: 1, createdAt: Self.now, updatedAt: Self.now, reviewDecision: nil,
            requestedUsers: ["user-a"], requestedTeams: [], isDirectRequest: true,
            requestedAt: Self.now, reviews: [], decisions: [], threads: [], comments: [],
            failedChecks: 0, ci: .passed, checks: HeadChecks(rollup: .passed, checks: []),
            headRef: "feature", headSHA: String(repeating: "a", count: 40), baseRef: "main",
            baseSHA: "", mergeable: .mergeable, isCrossRepository: false,
            viewerPendingReviewID: nil, viewerReviews: [], approvals: 0, truncatedThreads: false,
            truncatedReviews: false, truncatedComments: false, truncatedChecks: false,
            mergeStatus: nil, mergeSettings: nil)
        let answer = PollAnswer(
            viewer: "user-a", toReview: toReview.isEmpty ? [] : [pull],
            mine: mine.isEmpty ? [] : [pull])
        let queue = PRQueue.make(
            PRQueueFacts(
                toReview: toReview, mine: mine, reviewed: [], closed: [], answer: answer,
                state: ReviewsState()))
        let listed = try #require(queue[row.id])
        var facts = OverviewFacts(row: listed)
        let before = OverviewPoints.all(facts)
        var known = known(row)
        if row.state == .toReview(.reviewed) || row.state == .toReview(.draftReady) {
            known.run = try Self.run("a", findings: 1)
        }
        facts.agent = try #require(AgentWork.make(known)).says
        let after = OverviewPoints.all(facts)
        let words = after.flatMap { [$0.name, $0.text ?? ""] }.joined(separator: " ").lowercased()
        #expect(before != after)
        #expect(!words.contains("huginn") && !words.contains("fix") && !words.contains("question"))
        #expect(after.allSatisfy { $0.goal == .review })
    }
}
