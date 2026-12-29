import BifrostTestSupport
import Foundation
import Testing

// What the bar, Feedback and Huginn's card say about the agent, and what they offer
// (docs/behaviour/review-window.md, "Huginn's work" and "Huginn's card").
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
        #expect(work.title == "Huginn review" && work.label == "Review with Huginn")
        expectEqual(work.line, "Carries out the review in a separate worktree.")
        #expect(names(work) == ["Review"] && active(work) == ["Review"])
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
        expectEqual(work.line, "3 reviews are already running.")
        expectEqual(names(work), ["Cancel"])
        known.facts.others = 0
        #expect(AgentWork.make(known)?.line == nil)
        // It has nothing to do with a slot then.
        known.facts.isHeldUp = true
        work = try #require(AgentWork.make(known))
        #expect(work.title == "Waiting" && work.label == "Waiting")
        work = try #require(AgentWork.make(self.known(try Self.row(.toReview(.trustNeeded)))))
        #expect(work.title == "Requires trust" && names(work) == ["Cancel"])
        // With a main window to do it in, that's what a click is for.
        for state in [RowState.toReview(.trustNeeded), .mine(.comments, .trustNeeded)] {
            var known = self.known(try Self.row(state))
            known.canTrust = true
            work = try #require(AgentWork.make(known))
            #expect(names(work) == ["Trust", "Cancel"] && work.acts(.trust))
            expectEqual(work.line, "Trust this repository to start.")
        }
    }

    @Test func aReviewThatRuns() throws {
        let row = try Self.row(.toReview(.reviewing))
        var work = try #require(AgentWork.make(known(row, session: .open, minutes: 3.4)))
        #expect(work.line == "3 minutes elapsed" && work.label == "Reviewing, 3m")
        expectEqual(names(work), ["Open session", "Stop"])
        // Nothing to stop or to open yet.
        work = try #require(AgentWork.make(known(row, minutes: 0)))
        #expect(work.line == "Just started" && work.label == "Reviewing")
        #expect(work.buttons.isEmpty && active(work).isEmpty)
        work = try #require(AgentWork.make(known(row, session: .needsYou, minutes: 3)))
        #expect(work.title == "Question" && work.label == "Question")
        var updating = known(row, session: .open, minutes: 1)
        updating.facts.isUpdating = true
        work = try #require(AgentWork.make(updating))
        #expect(work.title == "Updating findings" && work.label == "Updating, 1m")
        var closed = known(row, session: .open, minutes: 3)
        closed.canOpenSession = false
        work = try #require(AgentWork.make(closed))
        expectEqual(names(work), ["Stop"])
    }

    @Test func aReviewThatIsDone() throws {
        var known = known(try Self.row(.toReview(.draftReady)), session: .open)
        known.run = try Self.run("a", findings: 3)
        known.findings = 3
        known.head = try Self.commit("a")
        var work = try #require(AgentWork.make(known))
        expectEqual(work.title, "Suggests: Request changes")
        expectEqual(work.line, "It loses a row. 3 findings to check.")
        expectEqual(work.label, "3 findings")
        expectEqual(names(work), ["View findings", "Open session", "Review"])
        // The same list as ever, without the findings the button is about.
        expectEqual(menu(work), ["Review", "Open session", "Stop session"])
        expectEqual(active(work), menu(work))
        known.findings = 0
        work = try #require(AgentWork.make(known))
        expectEqual(work.line, "It loses a row. All findings checked.")
        expectEqual(work.label, "Reviewed")
        known.run = try Self.run("a", findings: 0)
        expectEqual(AgentWork.make(known)?.line, "It loses a row. No findings.")

        known.head = try Self.commit("c")
        work = try #require(AgentWork.make(known))
        #expect(work.title == "New commits since last review" && work.label == "Review changes")
        expectEqual(work.line, "Latest commits not reviewed.")
        expectEqual(names(work), ["Review changes", "View findings", "Open session"])
        known.newCommits = 2
        // Findings that have been updated are still about the commit the agent read.
        known.facts.update = FindingsUpdate(canStart: true)
        expectEqual(
            AgentWork.make(known)?.line,
            "Latest 2 commits not reviewed.")
    }

    // Everything again is on offer whenever there's been a review, Huginn's or yours. The first one
    // only says that it's about what's new when something is.
    @Test func everythingCanBeReadAgain() throws {
        func offered(_ seen: ReviewRow.SeenBefore?) throws -> [String] {
            let row = try Self.row(.toReview(.waitingForYou)) { $0.seenBefore = seen }
            let work = try #require(AgentWork.make(known(row)))
            #expect(!work.buttons.contains(.item(.fullReview)))
            return Array(menu(work).prefix(2))
        }
        expectEqual(try offered(nil).contains("Full re-review"), false)
        expectEqual(try offered(.newest), ["Review", "Full re-review"])
        expectEqual(try offered(.older), ["Review changes", "Full re-review"])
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
        #expect(names(last) == ["Review changes"] && !last.acts(.item(.review)))
        #expect(last.whyOff == checks && last.trouble == checks)
        last = try work(.toReview(.draftReady), hasRun: true)
        #expect(names(last) == ["View findings", "Review changes"] && last.acts(.findings))
        last = try work(.toReview(.failed("It ran out of time.")))
        #expect(last.line == "It ran out of time." && last.trouble == checks)
        #expect(names(last) == ["Review"] && !last.acts(.item(.review)))
        // Nobody has asked you since your review.
        last = try work(.reviewed(.comment), hasRun: true)
        expectEqual(last.trouble, "Huginn can review this again once a review is requested.")
        #expect(names(last) == ["View findings", "Review changes"] && !last.acts(.item(.review)))
    }

    // You've gone on talking to it after the round.
    @Test func aSessionThatWaitsForYouComesFirst() throws {
        var known = known(try Self.row(.toReview(.draftReady)), session: .needsYou)
        known.run = try Self.run("a", findings: 3)
        known.findings = 3
        known.head = try Self.commit("a")
        var work = try #require(AgentWork.make(known))
        #expect(work.title == "Question" && work.icon == .needsYou)
        #expect(names(work) == ["Open session", "View findings"] && work.says.isEmpty)
        #expect(active(work).contains("Review") && !work.naming.isWorking)
        known.facts.row = try Self.row(.reviewed(.comment))
        expectEqual(AgentWork.make(known)?.title, "Question")
        let failed = try Self.row(.mine(.comments, .error("No")))
        work = try #require(AgentWork.make(self.known(failed, session: .needsYou)))
        #expect(work.title == "Question" && work.trouble == "No")
        // With nowhere to open it, there's no button for that.
        known.canOpenSession = false
        expectEqual(AgentWork.make(known)?.buttons.contains(.item(.openSession)), false)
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
        expectEqual(work.label, "Review")
        // It stopped to ask. A click on "Question" must not start another one.
        let asked = RoundFailure.blocked.message(for: .review)
        work = try #require(AgentWork.make(known(try Self.row(.toReview(.failed(asked))))))
        #expect(work.title == AgentText.question && work.line == AgentText.asked)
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
        #expect(names(work) == ["Answer", "View fix"] && !work.says.contains(.fixes))
        known.facts.row?.state = .mine(.comments, .proposals(proposals: 2, questions: 0))
        work = try #require(AgentWork.make(known))
        #expect(work.title == "2 fixes ready" && names(work) == ["View fixes"])
        expectEqual(work.line, "Review the fixes before pushing them.")
        expectEqual(work.says, [.fixes])
        // A reply and a ticket edit aren't fixes, and each has its own button.
        known.facts.row?.replies = 1
        work = try #require(AgentWork.make(known))
        #expect(work.title == "1 fix and 1 reply ready" && work.label == "2 to review")
        expectEqual(work.line, "Review each one before you apply it.")
        expectEqual(names(work), ["View fix", "View reply"])
        #expect(work.says == [.fixes, .replies] && work.icon == .fix)
        known.facts.row?.replies = 2
        work = try #require(AgentWork.make(known))
        #expect(work.title == "2 replies ready" && work.label == work.title)
        expectEqual(work.line, "Review the replies before posting them.")
        #expect(names(work) == ["View replies"] && work.says == [.replies])
        known.facts.row?.replies = 0
        known.facts.row?.ticketEdits = 2
        work = try #require(AgentWork.make(known))
        #expect(work.title == "2 ticket edits ready" && names(work) == ["View ticket edits"])
        known.facts.row?.replies = 1
        known.facts.row?.ticketEdits = 1
        expectEqual(AgentWork.make(known)?.icon, .reply)
        known.facts.row?.state = .mine(.comments, .proposals(proposals: 1, questions: 0))
        known.facts.row?.replies = 0
        expectEqual(AgentWork.make(known)?.title, "Ticket edit ready")
        known.facts.row?.ticketEdits = 0
        known.facts.row?.replies = 1
        work = try #require(AgentWork.make(known))
        #expect(work.title == "Reply ready" && names(work) == ["View reply"])
        known.facts.row?.replies = 0
        known.facts.row?.state = .mine(.comments, .proposals(proposals: 2, questions: 0))
        // One of the two is something to pick from, which is a question.
        known.facts.row?.choices = 1
        work = try #require(AgentWork.make(known))
        expectEqual(work.title, "1 question")
        expectEqual(names(work), ["Answer", "View fix"])
        known.facts.row?.choices = 2
        expectEqual(AgentWork.make(known).map(names), ["Answer"])
        // Once it's answered there's nothing left to press.
        known.canAnswer = false
        expectEqual(AgentWork.make(known).map(names), [])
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
        try expectEqual(work(.waitsForYou("Look."), .open).buttons.first, .item(.openSession))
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
        #expect(!work.acts(.item(.handleNow)) && !active(work).isEmpty)
        // Cancel is in the place of Stop while there's nothing to stop yet.
        known = self.known(try Self.row(.mine(.comments, .queued)))
        work = try #require(AgentWork.make(known))
        #expect(menu(work) == list.dropLast() + ["Cancel"] && active(work) == ["Cancel"])
        // It looks again at what stopped the last round, which isn't about comments.
        work = try #require(
            AgentWork.make(self.known(try Self.row(.mine(.comments, .waitsForYou("Look."))))))
        expectEqual(active(work), ["Check again"])
        // Try again has no place of its own in the list, and the card doesn't have it here.
        known.facts.row = try Self.row(
            .mine(.comments, .proposals(proposals: 1, questions: 0, reason: "Stopped."))
        ) { $0.unsentUpdates = true }
        work = try #require(AgentWork.make(known))
        #expect(names(work) == ["View fix"] && active(work).contains("Try again"))
        let failed = try #require(
            AgentWork.make(self.known(try Self.row(.toReview(.failed("No"))))))
        expectEqual(menu(failed), ["Try again", "Open session", "Stop session"])
    }

    // MARK: - The card

    // The card, and the names of its buttons.
    private func card(_ known: AgentWork.Known) throws -> (need: AgentWork.Need, names: [String]) {
        let work = try #require(AgentWork.make(known))
        let need = try #require(work.needsYou)
        #expect(need.buttons.allSatisfy(work.acts))
        return (need, need.buttons.map { AgentText.card($0, work.naming) })
    }

    @Test func theCardOffersAReview() throws {
        var known = known(try Self.row(.toReview(.waitingForYou)))
        var (need, names) = try card(known)
        #expect(need.title == "Huginn" && need.line == "Not reviewed" && names == ["Review"])
        known.facts.row = try Self.row(.toReview(.newCommits))
        known.newCommits = 3
        (need, names) = try card(known)
        #expect(need.line == "3 commits not reviewed" && names == ["Review changes"])
        known.newCommits = nil
        try expectEqual(card(known).need.line, "New commits not reviewed")
        // Nobody can start one, so there's nothing for you to do.
        known.facts.row?.reviewable = false
        known.facts.row?.isStoppedByChecks = true
        expectEqual(AgentWork.make(known)?.needsYou, nil)
        known.facts.row?.state = .toReview(.waitingForYou)
        expectEqual(AgentWork.make(known)?.needsYou, nil)
    }

    @Test func theCardHasTheOneQuestion() throws {
        let id = CardID.item(try #require(NodeID("T1")))
        var known = known(
            try Self.row(.mine(.comments, .proposals(proposals: 0, questions: 1))))
        known.asked = id
        var (need, names) = try card(known)
        #expect(need.line == "Question" && need.inside == .question(id) && names.isEmpty)
        // With something to look at besides, that has its button.
        known.facts.row?.state = .mine(.comments, .proposals(proposals: 1, questions: 1))
        (need, names) = try card(known)
        #expect(need.line == "Question, 1 fix ready" && names == ["View fix"])
        known.facts.row?.state = .mine(.comments, .proposals(proposals: 0, questions: 2))
        known.asked = nil
        (need, names) = try card(known)
        #expect(need.line == "2 questions" && need.inside == nil && names == ["Answer"])
        // The one you're answering keeps its box while another comes in.
        known.opened = .question(id)
        try expectEqual(card(known).need.inside, .question(id))
        // Once it's answered there's nothing left to do.
        (known.opened, known.canAnswer) = (nil, false)
        expectEqual(AgentWork.make(known)?.needsYou, nil)
        let inSession = self.known(try Self.row(.toReview(.reviewing)), session: .needsYou)
        (need, names) = try card(inSession)
        #expect(need.line == "Question" && names == ["Open session"])
    }

    @Test func theCardHasWhatIsReady() throws {
        let id = CardID.item(try #require(NodeID("T1")))
        var known = known(
            try Self.row(.mine(.comments, .proposals(proposals: 1, questions: 0))))
        known.fixes = [AgentWork.Item(id: id, state: "Fix ready", name: "fix: two")]
        var (need, names) = try card(known)
        #expect(need.title == "Fix ready" && need.line == "fix: two" && need.inside == .fix(id))
        expectEqual(names, ["View fix"])
        known.facts.row?.replies = 1
        known.held = AgentWork.Item(id: id, state: "Reply ready", name: "To user-b")
        (need, names) = try card(known)
        #expect(need.title == "Reply ready" && need.line == "To user-b" && need.inside == nil)
        expectEqual(names, ["View"])
        known.facts.row?.state = .mine(
            .comments, .proposals(proposals: 3, questions: 0, reason: "Stopped."))
        known.facts.row?.replies = 2
        known.applyAll = 3
        (need, names) = try card(known)
        #expect(need.title == "1 fix and 2 replies ready" && need.trouble == "Stopped.")
        expectEqual(names, ["View", "Apply all (3)"])
        // The fix you've opened in it stays open, also when a round starts.
        known.opened = .fix(id)
        try expectEqual(card(known).need.inside, .fix(id))
        known.facts.row?.state = .mine(.comments, .fixing(1))
        try expectEqual(card(known).need.inside, .fix(id))
    }

    // One button for all of them could only open the first.
    @Test func eachOfSeveralFixesIsInTheCard() throws {
        let ids = try ["T1", "T2"].map { CardID.item(try #require(NodeID($0))) }
        var known = known(
            try Self.row(.mine(.comments, .proposals(proposals: 2, questions: 0))))
        known.fixes = ids.map { AgentWork.Item(id: $0, state: "Fix ready", name: "fix: two") }
        known.applyAll = 2
        var (need, names) = try card(known)
        #expect(need.title == "2 fixes ready" && need.fixes == known.fixes && need.inside == nil)
        expectEqual(names, ["Apply all (2)"])
        // What's ready besides says what it is, as those have a View as well.
        known.facts.row?.state = .mine(.comments, .proposals(proposals: 3, questions: 0))
        known.facts.row?.replies = 1
        (need, names) = try card(known)
        #expect(need.title == "2 fixes and 1 reply ready")
        expectEqual(names, ["View reply", "Apply all (2)"])
        // The one you've opened is there by itself.
        known.opened = .fix(ids[1])
        (need, names) = try card(known)
        #expect(need.inside == .fix(ids[1]) && need.fixes.isEmpty)
    }

    @Test func theCardSaysWhatStoppedTheAgent() throws {
        func card(
            _ state: RowState, _ change: (inout ReviewRow) -> Void = { _ in }
        ) throws -> (need: AgentWork.Need, names: [String]) {
            var known = known(try Self.row(state, change))
            known.canTrust = true
            return try self.card(known)
        }
        var (need, names) = try card(.toReview(.failed("It ran out of time.")))
        #expect(need.title == "Review failed" && need.line == "It ran out of time.")
        expectEqual(names, ["Try again"])
        (need, names) = try card(.mine(.comments, .error("No")))
        #expect(need.title == "Huginn error" && need.line == "No" && names == ["Try again"])
        (need, names) = try card(.toReview(.trustNeeded))
        #expect(need.title == "Requires trust" && need.line == "repo" && names == ["Trust"])
        (need, names) = try card(.mine(.comments, .unpushedChanges)) { $0.unsavedFiles = 3 }
        #expect(need.title == "Unpushed changes" && names == ["Check again"])
        expectEqual(need.line, "Changes in 3 files aren\u{2019}t on GitHub yet.")
        (need, names) = try card(.mine(.comments, .askAgain))
        #expect(need.title == "Change not applied" && names == ["Check again"])
        let commit = try Self.commit("a")
        (need, names) = try card(.mine(.comments, .mergeReady(nil))) {
            $0.merge = WaitingMerge(
                commit: commit, head: commit, base: commit, branch: "a", target: "main",
                files: ["src/a.ts"])
        }
        #expect(need.title == "Conflicts resolved" && need.line == "a.ts")
        expectEqual(names, ["View merge"])
    }

    // The rows say how it stands then.
    @Test func withNothingForYouToDoThereIsNoCard() throws {
        for state in [RowState.toReview(.queued), .toReview(.reviewing), .mine(.comments, .cloning),
            .mine(.comments, .queued), .mine(.comments, .fixing(2)), .mine(.comments, .waiting),
        ] {
            let work = AgentWork.make(known(try Self.row(state, waiting: 2), minutes: 1))
            // Then the heading in Feedback says how it stands.
            #expect(work != nil && work?.needsYou == nil && work?.standing != nil, "\(state)")
        }
        var done = known(try Self.row(.toReview(.draftReady)), session: .open)
        done.run = try Self.run("a", findings: 3)
        done.head = try Self.commit("a")
        #expect(AgentWork.make(done).map { $0.needsYou == nil && $0.standing == nil } == true)
        var row = try Self.row(.toReview(.waitingForYou))
        (row.reviewable, row.isStoppedByChecks) = (false, true)
        expectEqual(AgentWork.make(known(row))?.standing, "Waiting for checks")
        row.state = .toReview(.reviewing)
        expectEqual(AgentWork.make(known(row, minutes: 3))?.standing, "Reviewing, 3m")
    }

    // MARK: - A build without an agent

    @Test func aBuildThatStartsNoAgentSaysSo() throws {
        var known = known(try Self.row(.toReview(.waitingForYou)))
        known.readsOnly = true
        var work = try #require(AgentWork.make(known))
        #expect(!work.acts(.item(.review)) && work.line == "Huginn is off in this version.")
        #expect(work.needsYou?.buttons == [.item(.review)] && work.whyOff == work.line)
        // What there is to read is still there.
        known.run = try Self.run("a", findings: 1)
        known.findings = 1
        work = try #require(AgentWork.make(known))
        #expect(work.acts(.findings) && !work.acts(.item(.review)))
        expectEqual(work.line, "It loses a row. 1 finding to check.")
    }
}
