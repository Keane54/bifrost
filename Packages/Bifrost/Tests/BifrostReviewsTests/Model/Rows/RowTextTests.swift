import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// The texts, the tips and the colours of the rows (docs/behaviour/reviews.md, "The rows").

private typealias R = Rows

private let ciFailingTip =
    "Checks failed on this pull request, so Bifrost won't review or approve it. It can be reviewed "
    + "again when they pass."
private let ciRunningTip =
    "The checks are still running. An agent can review now, but you can approve only when they've "
        + "passed."

// The one For review row of the PR, with a state that saw its request after the turn-on.
private func row(
    _ pr: PullRequest, _ change: (inout ReviewsState) throws -> Void = { _ in }
) throws -> ReviewRow {
    var state = R.turnedOn()
    state.requests[pr.key] = RequestMark(firstSeen: R.at(-60), baseline: false)
    try change(&state)
    return try #require(R.toReview(R.answer(toReview: [pr]), state).first)
}

private func mark(
    _ value: Recommendation, why: String = "", review: String? = nil, deleted: Bool = false
) throws -> RecommendationMark {
    RecommendationMark(
        value: value, why: why, headSHA: try R.commit("a"), reviewID: try review.map(R.node),
        at: R.at(-5), deleted: deleted)
}

private func label(_ text: String, _ tone: RowTone, _ tip: String? = nil) -> RowLabel {
    RowLabel(text: text, tone: tone, tip: tip)
}

// A draft comment of the review: a summary has no path.
private func draft(_ review: String, path: String) throws -> DraftRecord {
    DraftRecord(
        reviewID: try R.node(review), pr: try R.key("owner-a/repo-a#1"), path: path, line: 1,
        body: "A comment.", at: R.at(-5))
}

@Suite("the row texts", .testTimeLimit)
struct RowTextTests {
    // A PR number never gets a thousands separator.
    @Test func thePRNumberHasNoThousandsSeparator() {
        #expect(RowText.number(2027) == "#2027")
        #expect(RowText.number(123_456) == "#123456")
        #expect(RowText.number(7) == "#7")
    }

    @Test func theAgeAndTheSizeTexts() {
        #expect(RowText.age(.seconds(-5)) == "just now")
        #expect(RowText.age(.seconds(59)) == "just now")
        #expect(RowText.age(.seconds(60)) == "1m ago")
        #expect(RowText.age(.seconds(3599)) == "59m ago")
        #expect(RowText.age(.seconds(3600)) == "1h ago")
        #expect(RowText.age(.seconds(86_399)) == "23h ago")
        #expect(RowText.age(.seconds(86_400 * 3 + 5)) == "3d ago")
        // A row keeps room for the longest age.
        #expect(RowText.longestAge(in: "3d ago") == "just now")
        #expect(RowText.longestAge(in: "reviewed 59m ago") == "reviewed just now")
        #expect(RowText.longestAge(in: "+12 \u{2212}3") == "+12 \u{2212}3")
        #expect(RowText.size(additions: 12, deletions: 3) == "+12 \u{2212}3")
        #expect(RowText.size(additions: 12, deletions: 0) == "+12")
        #expect(RowText.size(additions: 0, deletions: 3) == "\u{2212}3")
        #expect(RowText.size(additions: 0, deletions: 0).isEmpty)
    }

    // Only a size gets colours, and never an author or an age.
    @Test func aSizeHasTwoParts() throws {
        func parts(_ note: String) throws -> [String?] {
            let parts = try #require(RowText.sizeParts(note))
            return [parts.added.map(String.init), parts.removed.map(String.init)]
        }
        #expect(try parts("+12 \u{2212}3") == ["+12", "\u{2212}3"])
        #expect(try parts("+12") == ["+12", nil])
        #expect(try parts("\u{2212}3") == [nil, "\u{2212}3"])
        for other in ["", "user-a", "2h ago", "+12 files", "12"] {
            #expect(RowText.sizeParts(other) == nil)
        }
    }

    @Test func theTextOfEachToReviewState() {
        let text = { (state: ToReviewState) in RowText.toReview(state, now: R.now) }
        #expect(text(.newRequest) == "")
        #expect(text(.draftReady) == "Draft ready")
        #expect(text(.reviewed) == "Looks good")
        #expect(text(.failed("No result.")) == "Review failed")
        #expect(text(.waitingForYou) == "Waiting for you")
        #expect(text(.reviewing) == "Reviewing")
        #expect(text(.queued) == "Queued")
        #expect(text(.paused(until: R.at(41.5))) == "Snoozed 42m")
        #expect(text(.paused(until: R.at(0.1))) == "Snoozed 1m")
        #expect(text(.paused(until: R.at(-3))) == "Snoozed 1m")
        #expect(text(.youApproved) == "You approved")
        #expect(text(.youRequestedChanges) == "You requested changes")
        #expect(text(.youCommented) == "You commented")
        #expect(text(.approvedByOthers) == "Approved by others")
        #expect(text(.teamRequest) == "Team request")
    }

    // A kept reviewed PR says when you reviewed it with the age of For review and shows your
    // verdict as For review does, and a Closed row's label is Merged in the accent or Closed in
    // dim, with no tip. A count of zero makes no commits note, the same as none.
    @Test func theTextsOfTheReviewedAndClosedRows() {
        #expect(RowText.reviewedAge(R.at(-60 * 48), now: R.now) == "reviewed 2d ago")
        #expect(RowText.reviewedAge(R.at(-0.5), now: R.now) == "reviewed just now")
        let verdicts: [(ReviewVerdict, ToReviewState)] = [
            (.approve, .youApproved), (.requestChanges, .youRequestedChanges),
            (.comment, .youCommented),
        ]
        for (verdict, state) in verdicts {
            let shown = label(
                RowText.toReview(state, now: R.now), verdict.tone, RowText.tip(state))
            #expect(RowText.verdict(verdict, now: R.now) == shown, "\(verdict)")
        }
        #expect(RowText.closure(.merged) == label("Merged", .accent))
        #expect(RowText.closure(.closed) == label("Closed", .dim))
        #expect(RowText.since(.count(0)) == nil)
        #expect(RowText.since(.none) == nil)
    }

    @Test func aRowWithNoResultShowsTheAuthorTheSizeAndTheAge() throws {
        let plain = try row(
            R.pull("owner-a/repo-a#1", title: "Fix the cache", requestedAt: R.at(-150)))
        #expect(plain.repo == "repo-a" && plain.title == "Fix the cache")
        #expect(plain.notes == ["user-a", "+12 \u{2212}3", "2h ago"])
        #expect(plain.status == RowLabel(text: "", tone: .plain, tip: nil))
        #expect(plain.dot == nil && plain.tag == nil && plain.review == nil)

        let key = try R.key("owner-a/repo-a#1")
        let failed = try row(R.pull(key.text)) {
            $0.prs[key, default: PRState()].lastError = "Claude didn't write a result."
        }
        #expect(failed.status == label("Review failed", .red, "Claude didn't write a result."))
    }

    @Test func claudesResultGivesTheTextTheLineTheDotAndTheTip() throws {
        let onGitHub = "Pending review on GitHub"
        let key = try R.key("owner-a/repo-a#1")
        let looksGood = try row(R.pull(key.text)) {
            $0.prs[key, default: PRState()].recommendation = try mark(
                .approve, why: "Small and safe.")
        }
        #expect(looksGood.toReviewState == .reviewed && looksGood.dot == .green)
        #expect(
            looksGood.status
                == RowLabel(
                    text: "Approval recommended", tone: .green,
                    tip: "The agent suggests: Approve - Small and safe."))
        #expect(looksGood.notes == ["The agent found nothing to change."])

        let comment = try row(R.pull(key.text, pending: "PRR_d1")) {
            $0.prs[key, default: PRState()].recommendation = try mark(.comment, review: "PRR_d1")
            $0.drafts = [
                try draft("PRR_d1", path: ""), try draft("PRR_d1", path: "src/a.swift"),
                try draft("PRR_d1", path: "src/b.swift"), try draft("PRR_x9", path: "src/c.swift"),
            ]
        }
        #expect(comment.toReviewState == .draftReady && comment.dot == .amber)
        #expect(
            comment.status
                == RowLabel(
                    text: "Draft ready", tone: .amber,
                    tip: "The agent suggests: Comment. Click Comment to check the draft and send "
                        + "it."))
        #expect(comment.notes == ["The agent drafted a summary and 2 comments.", onGitHub])

        let changes = try row(R.pull(key.text, pending: "PRR_d2")) {
            $0.prs[key, default: PRState()].recommendation = try mark(
                .requestChanges, why: "It drops data.", review: "PRR_d2")
            $0.drafts = [try draft("PRR_d2", path: "src/a.swift")]
        }
        #expect(changes.dot == .red && changes.notes == ["The agent drafted 1 comment.", onGitHub])
        #expect(
            changes.status
                == RowLabel(
                    text: "Changes required", tone: .red,
                    tip: "The agent suggests: Request changes - It drops data. Click Request "
                        + "changes to check the draft and send it."))

        let approve = try row(R.pull(key.text, pending: "PRR_d3")) {
            $0.prs[key, default: PRState()].recommendation = try mark(.approve, review: "PRR_d3")
            $0.drafts = [try draft("PRR_d3", path: "")]
        }
        #expect(approve.notes == ["The agent drafted a summary.", onGitHub])
        #expect(
            approve.status.tip
                == "The agent suggests: Approve. Click Approve to check the agent's draft.")

        // Bifrost kept no draft comment of the review.
        let unknown = try row(R.pull(key.text, pending: "PRR_d4")) {
            $0.prs[key, default: PRState()].recommendation = try mark(.comment, review: "PRR_d4")
        }
        #expect(unknown.notes == ["The agent drafted a review.", onGitHub])

        // A pending review of the user has no mark of Claude.
        let own = try row(R.pull(key.text, pending: "PRR_u1")) {
            $0.prs[key, default: PRState()].recommendation = try mark(.comment, review: "PRR_d1")
        }
        #expect(own.status == RowLabel(text: "Draft ready", tone: .plain, tip: nil))
        #expect(own.dot == nil && own.notes.count == 4 && own.notes.last == onGitHub)

        let deleted = try row(R.pull(key.text)) {
            $0.prs[key, default: PRState()].recommendation = try mark(.comment, deleted: true)
        }
        #expect(deleted.toReviewState == .reviewed && deleted.dot == .dim)
        #expect(
            deleted.status
                == RowLabel(
                    text: "Draft deleted", tone: .dim,
                    tip: "You deleted the agent's draft. Click Approve to approve this pull "
                        + "request."))
        #expect(deleted.notes == ["You deleted the agent's draft. Approve when you're ready."])
    }

    // Claude's review on an older commit than the head: New commits, with its tip and no verdict,
    // no dot and no Approve. The same review on the head keeps its result and its Approve. CI that
    // fails on the new head still shows CI failing.
    @Test func aReviewOnAnOlderCommitShowsNewCommits() throws {
        let key = try R.key("owner-a/repo-a#1")
        let tip = "The agent reviewed an older commit. Review again to check the new changes."
        func old(_ review: String?) throws -> RecommendationMark {
            RecommendationMark(
                value: .approve, why: "", headSHA: try R.commit("c"),
                reviewID: try review.map(R.node), at: R.at(-5))
        }
        for review in [nil, "PRR_d1"] {
            let pr = try R.pull(
                key.text, pending: review,
                checks: HeadChecks(rollup: .passed, onHead: true, testMerge: .none))
            let stale = try row(pr) {
                $0.prs[key, default: PRState()].recommendation = try old(review)
            }
            #expect(stale.toReviewState == .newCommits)
            #expect(stale.status == label("New commits", .amber, tip))
            #expect(stale.approve == nil && stale.dot == nil && stale.reviewable)
            #expect(stale.notes.count == (review == nil ? 3 : 4))
            let current = try row(pr) {
                $0.prs[key, default: PRState()].recommendation = try mark(.approve, review: review)
            }
            #expect(current.status.text == "Approval recommended" && current.approve == .ready)
            let failing = try row(try R.pull(key.text, ci: .failing, pending: review)) {
                $0.prs[key, default: PRState()].recommendation = try old(review)
            }
            #expect(failing.status.text == "Checks failed" && failing.approve == nil)
            #expect(!failing.reviewable)
        }
        #expect(RowText.toReview(.newCommits, now: R.now) == "New commits")
    }

    // The note counts the checks that began before the target changed, and only a run of GitHub
    // Actions brings up a re-run. A check from later, one with no time and a target that never
    // changed give none.
    @Test func theNoteOfAnOlderTargetCountsItsChecks() throws {
        let source = CheckSource.actions(
            job: try #require(JobID(1)), run: try #require(RunID(1)))
        func check(_ began: Date?, _ source: CheckSource = .status) -> HeadCheck {
            HeadCheck(name: "test", outcome: .passed, source: source, began: began)
        }
        func note(_ checks: [HeadCheck], cut: Bool = false, base: String = "main") -> String? {
            RowText.oldTarget(
                HeadChecks(
                    rollup: .passed, checks: checks, cut: cut, onHead: true,
                    targetChanged: R.at(-5)),
                base: base)
        }
        let (old, new) = (R.at(-9), R.at(-1))
        #expect(
            note([check(old, source), check(old), check(new), check(nil), check(new)])
                == "2 of 5 checks started before the target changed to main. They may not have "
                + "tested these changes against it. Re-running them tests the old target again.")
        #expect(
            note([check(old), check(new)])
                == "1 of 2 checks started before the target changed to main. It may not have "
                + "tested these changes against it.")
        #expect(note([check(old), check(old)])?.hasPrefix("All 2 checks started") == true)
        #expect(note([check(old)], cut: true)?.hasPrefix("At least 1 check started") == true)
        #expect(note([check(old)], base: "ma\u{200B}in")?.contains("to main.") == true)
        #expect(note([check(new), check(nil)]) == nil && note([]) == nil)
        #expect(
            RowText.oldTarget(HeadChecks(checks: [check(old)], onHead: true), base: "main") == nil)
    }

    @Test func approvedByOthersSaysHowManyApproved() throws {
        let line = { (approvals: Int) in
            try row(R.pull("owner-a/repo-a#1", decision: .approved, approvals: approvals)).notes
        }
        #expect(try line(0) == ["Others approved it, so you don't need to review it."])
        #expect(try line(1) == ["1 person approved it, so you don't need to review it."])
        #expect(try line(3) == ["3 people approved it, so you don't need to review it."])
        let shown = try row(R.pull("owner-a/repo-a#1", decision: .approved))
        #expect(shown.status == RowLabel(text: "Approved by others", tone: .dim, tip: nil))
        #expect(shown.dot == .dim)
    }

    @Test func ciReplacesTheStatusTextOfSomeStates() throws {
        let key = try R.key("owner-a/repo-a#1")
        #expect(
            try row(R.pull(key.text, ci: .running)).status
                == RowLabel(text: "Checks running", tone: .dim, tip: ciRunningTip))
        #expect(
            try row(R.pull(key.text, ci: .failing)).status
                == RowLabel(text: "Checks failed", tone: .red, tip: ciFailingTip))
        #expect(try row(R.pull(key.text, ci: .passed)).status.text == "")

        // A row of Claude's result keeps its line and its dot.
        let reviewed = try row(R.pull(key.text, ci: .running)) {
            $0.prs[key, default: PRState()].recommendation = try mark(.approve)
        }
        #expect(reviewed.status.text == "Checks running" && reviewed.dot == .green)
        #expect(reviewed.notes == ["The agent found nothing to change."])

        // A session, a state of the user and approved by others keep their own text.
        let reviewing = try row(R.pull(key.text, ci: .failing)) {
            $0.queue = [QueueEntry(pr: key, kind: .review, at: R.at(-1))]
        }
        #expect(reviewing.status.text == "Queued")
        #expect(try row(R.pull(key.text, decision: .approved, ci: .failing)).status.text
            == "Approved by others")
    }

    @Test func theTipsOfTheToReviewStates() throws {
        let key = try R.key("owner-a/repo-a#1")
        let queued = try row(R.pull(key.text)) {
            $0.queue = [QueueEntry(pr: key, kind: .review, at: R.at(-1))]
        }
        #expect(queued.status == label("Queued", .plain, "Waiting for a free review slot."))
        let reviewing = try row(R.pull(key.text)) {
            $0.prs[key, default: PRState()].round = ActiveRound(
                phase: .running, startedAt: R.at(-1), at: R.at(-2), kind: .review)
        }
        #expect(reviewing.status.tip == "The agent is reviewing this pull request.")
        let opinion = ViewerOpinion(state: .approved, commit: R.head, submittedAt: R.at(-1))
        let approved = try row(R.pull(key.text, viewerReviews: [opinion])) {
            $0.requests[key]?.baseline = true
        }
        #expect(
            approved.status
                == RowLabel(
                    text: "You approved", tone: .green,
                    tip: "You approved this pull request on GitHub."))
        // The other reviews of the user have the colour of the review, also while CI runs.
        let changes = ViewerOpinion(
            state: .changesRequested, commit: R.head, submittedAt: R.at(-1))
        let requested = try row(R.pull(key.text, ci: .running, viewerReviews: [changes])) {
            $0.requests[key]?.baseline = true
        }
        #expect(
            requested.status
                == RowLabel(
                    text: "You requested changes", tone: .red,
                    tip: "You requested changes on this pull request on GitHub."))
        let comment = ViewerOpinion(state: .commented, commit: R.head, submittedAt: R.at(-1))
        let commented = try row(R.pull(key.text, ci: .failing, viewerReviews: [comment])) {
            $0.requests[key]?.baseline = true
        }
        #expect(
            commented.status
                == RowLabel(
                    text: "You commented", tone: .amber,
                    tip: "You commented on this pull request on GitHub."))
        let waiting = try row(R.pull(key.text)) { $0.requests[key]?.baseline = true }
        #expect(waiting.status == RowLabel(text: "Waiting for you", tone: .plain, tip: nil))
        let paused = try row(R.pull(key.text)) { $0.pauses[key] = R.at(30) }
        #expect(paused.status == RowLabel(text: "Snoozed 30m", tone: .plain, tip: nil))
    }

    // The progress of a review write: the text colour while it runs, then the colour of the
    // review once GitHub confirmed it.
    @Test func theTextOfEachProgressOfAReviewWrite() {
        let running: [ReviewVerdict: String] = [
            .approve: "Approving\u{2026}", .comment: "Commenting\u{2026}",
            .requestChanges: "Requesting changes\u{2026}",
        ]
        for (review, text) in running {
            #expect(RowText.progress(.running(review)) == label(text, .plain))
        }
        #expect(RowText.progress(.confirmed(.approve)) == label("Approved", .green))
        #expect(RowText.progress(.confirmed(.comment)) == label("Commented", .amber))
        #expect(RowText.progress(.confirmed(.requestChanges)) == label("Changes requested", .red))
    }

    // The line of an approval counts Claude's findings: the kinds that are not 0, in the order
    // bugs, minor points, nits, each in the singular or the plural, joined as in a sentence.
    @Test func theFindingsLineCountsEachKind() {
        func found(_ kinds: [FindingKind]) -> String {
            RowText.found(kinds.map { Finding(kind: $0, place: nil, body: "A.", onDiff: false) })
        }
        #expect(found([]) == "The agent found nothing to change.")
        #expect(found([.nit]) == "The agent found only 1 nit.")
        #expect(found([.nit, .nit, .nit]) == "The agent found only 3 nits.")
        #expect(found([.bug]) == "The agent found 1 bug.")
        #expect(found([.bug, .bug]) == "The agent found 2 bugs.")
        #expect(found([.minor]) == "The agent found 1 minor point.")
        #expect(found([.minor, .minor]) == "The agent found 2 minor points.")
        #expect(found([.bug, .minor]) == "The agent found 1 bug and 1 minor point.")
        #expect(found([.minor, .nit, .minor]) == "The agent found 2 minor points and 1 nit.")
        #expect(found([.nit, .bug, .nit]) == "The agent found 1 bug and 2 nits.")
        #expect(
            found([.minor, .bug, .nit, .bug, .minor])
                == "The agent found 2 bugs, 2 minor points and 1 nit.")
        #expect(found([.nit, .minor, .bug]) == "The agent found 1 bug, 1 minor point and 1 nit.")
    }

    // The tip of an approval says what Approve does: nothing found, only nits, a finding above a
    // nit, and Claude's old Approve draft. The recommendation line is "Claude suggests: Approve -
    // why", and Bifrost adds the punctuation. A why that ends a sentence gets no second full
    // stop, and loses it before a comma. No why gives "Claude suggests: Approve".
    @Test func theTipOfAnApprovalSaysWhatApproveDoes() throws {
        let key = try R.key("owner-a/repo-a#1")
        func tip(
            _ kinds: [FindingKind], why: String = "the retry change is correct", draft: Bool = false
        ) throws -> String? {
            let findings = kinds.map { Finding(kind: $0, place: nil, body: "A.", onDiff: false) }
            return try row(R.pull(key.text, pending: draft ? "PRR_d1" : nil)) {
                $0.prs[key, default: PRState()].recommendation = RecommendationMark(
                    value: .approve, why: why, headSHA: try R.commit("a"),
                    reviewID: draft ? try R.node("PRR_d1") : nil, at: R.at(-5),
                    findings: findings)
            }.status.tip
        }
        #expect(try tip([]) == "The agent suggests: Approve - the retry change is correct.")
        #expect(
            try tip([.nit, .nit])
                == "The agent suggests: Approve - the retry change is correct, so approving won't "
                + "post nits. To read them, check the agent's review from the menu.")
        #expect(
            try tip([.minor, .nit])
                == "The agent suggests: Approve - the retry change is correct. Click Approve to "
                + "check the agent's findings.")
        #expect(
            try tip([], draft: true)
                == "The agent suggests: Approve - the retry change is correct. Click Approve to "
                + "check the agent's draft.")
        // The punctuation of an old why, and of no why.
        #expect(try tip([], why: "Small and safe.") == "The agent suggests: Approve - Small and "
            + "safe.")
        #expect(
            try tip([.bug], why: "Small and safe.")
                == "The agent suggests: Approve - Small and safe. Click Approve to check the "
                + "agent's findings.")
        #expect(
            try tip([.nit], why: "Small and safe.")
                == "The agent suggests: Approve - Small and safe, so approving won't post nits. To "
                + "read them, check the agent's review from the menu.")
        #expect(try tip([], why: "Is it safe?") == "The agent suggests: Approve - Is it safe?")
        #expect(try tip([], why: "") == "The agent suggests: Approve.")
        #expect(
            try tip([.nit], why: "")
                == "The agent suggests: Approve, so approving won't post nits. To read them, check "
                + "the agent's review from the menu.")
    }

    @Test func theTextsAndTipsOfTheMyPRsTab() throws {
        #expect(RowText.status(.changesRequested, cut: false) == label("Changes requested", .red))
        #expect(RowText.status(.comments, cut: false) == label("Comments", .blue))
        #expect(RowText.status(.approved, cut: false) == label("Approved", .green))
        #expect(
            RowText.status(.pending, cut: true)
                == label(
                    "Pending review", .dim, "Bifrost read only the newest items of this PR."))
        #expect(RowText.status(.drafted, cut: false) == label("In draft", .dim))
        #expect(
            RowText.status(.drafted, cut: true)
                == label("In draft", .dim, "Bifrost read only the newest items of this PR."))

        let trust =
            "Bifrost needs you to trust this repository first. Click Trust at the top of the panel."
        let fork =
            "This pull request comes from a fork. Bifrost can't push there, so the agent leaves "
            + "its comments to you."
        let expected: [(ClaudeState, RowLabel)] = [
            (.proposals(proposals: 1, questions: 0), label("1 proposal pending", .amber)),
            (
                .proposals(proposals: 1, questions: 0, reason: "The push stopped."),
                label("1 proposal pending", .amber, "The push stopped.")
            ),
            (.proposals(proposals: 0, questions: 2), label("2 questions pending", .amber)),
            (.fixing(1), label("Fixing 1", .plain, "The agent is working on 1 comment.")),
            (.fixing(3), label("Fixing 3", .plain, "The agent is working on 3 comments.")),
            (.queued, label("Queued", .dim, "Waiting for a free session slot.")),
            (.trustNeeded, label("Trust needed", .dim, trust)),
            (.cloning, label("Cloning", .dim, "Bifrost is copying this repository.")),
            (.waiting, label("Waiting", .dim)),
            (.error("The push failed."), label("Error", .red, "The push failed.")),
            (.fork, label("Fork", .dim, fork)),
            (
                .unpushedChanges,
                label(
                    "Unpushed changes", .amber,
                    "Bifrost won't merge the base branch over changes that aren't on GitHub. Ask "
                        + "the agent to commit them, or discard them.")
            ),
            (
                .unpushedComments,
                label(
                    "Unpushed changes", .amber,
                    "Bifrost won't address new comments over changes that aren't on GitHub. Ask "
                        + "the agent to commit them, or discard them.")
            ),
            (
                .askAgain,
                label(
                    "Ask again", .amber,
                    "Bifrost didn't apply your change, because the agent was busy resolving "
                        + "conflicts. Discard the edits the agent made for your request so the "
                        + "merge can be resolved first, then ask again.")
            ),
            (
                .waitsForYou("Your change is still here."),
                label("Needs you", .red, "Your change is still here.")
            ),
        ]
        for (state, label) in expected {
            #expect(RowText.claude(state) == label)
        }
        // The Merge button shows in the place of the text, so a row that can merge has none.
        let offer = MergeOffer(
            head: try R.commit("a"), base: "main", method: .squash, methods: [.squash])
        // A queued round names what holds its PR up, when it isn't a free slot.
        let other = "Waiting until Bifrost has finished something else on this pull request."
        #expect(RowText.claude(.queued, heldUp: true) == label("Queued", .dim, other))
        #expect(RowText.tip(.queued, heldUp: true) == other)
        #expect(RowText.claude(.readyToMerge(offer)) == label("", .plain))

        let member = R.person("user-e")
        var state = R.turnedOn()
        state.fixFrom = R.at(-100)
        let pr = try R.pull(
            "owner-a/repo-a#1", title: "Rework the menu",
            reviews: [
                R.review("PRR_c1", by: R.copilot, .commented, at: R.at(-300)),
                R.review("PRR_c2", by: R.copilot, .commented, at: R.at(-100)),
            ],
            threads: [
                R.thread("PRRT_1", by: R.copilot, review: "PRR_c2"),
                R.thread("PRRT_2", by: R.copilot, review: "PRR_c2"),
                R.thread("PRRT_3", by: R.copilot, review: "PRR_c2"),
                R.thread("PRRT_4", by: member, at: R.at(-200)),
                R.thread("PRRT_5", by: member, at: R.at(-200)),
            ],
            failedChecks: 2)
        let shown = try #require(R.mine(R.answer(mine: [pr]), state).first)
        #expect(shown.repo == "repo-a" && shown.title == "Rework the menu")
        #expect(shown.tag == RowLabel(text: "\u{2715}", tone: .red, tip: "2 checks failed"))
        #expect(shown.notes == ["Copilot: 3 more", "2 older comments"])
        #expect(shown.review == RowText.status(.comments, cut: false))
        #expect(shown.status == RowText.claude(.waiting))
        #expect(!shown.flash && shown.dot == nil)
        let one = try #require(
            R.mine(R.answer(mine: [try R.pull("owner-a/repo-a#1", failedChecks: 1)]), state).first)
        #expect(one.tag?.tip == "1 check failed" && one.notes.isEmpty)
    }

    // CI running on a PR with no failed checks gives the amber loader with its tip in the slot of
    // the cross, and CI passed gives the green tick there. Failed checks give the cross, and no CI
    // gives no mark.
    @Test func runningCIShowsTheLoaderInPlaceOfTheCross() throws {
        let state = R.turnedOn()
        func tag(_ failed: Int, _ ci: CIState?) throws -> RowLabel? {
            let pr = try R.pull("owner-a/repo-a#1", ci: ci, failedChecks: failed)
            return try #require(R.mine(R.answer(mine: [pr]), state).first).tag
        }
        let running = CIState.running
        #expect(
            try tag(0, running)
                == RowLabel(text: "", tone: .amber, tip: "The checks are running.", loader: true))
        // A count beside a running rollup is an older or cancelled run, so the loader still shows.
        #expect(
            try tag(2, running)
                == RowLabel(text: "", tone: .amber, tip: "The checks are running.", loader: true))
        #expect(
            try tag(2, .failing) == RowLabel(text: "\u{2715}", tone: .red, tip: "2 checks failed"))
        let tick = RowLabel(text: "\u{2713}", tone: .green, tip: "The checks passed.")
        #expect(try tag(0, .passed) == tick)
        #expect(try tag(2, .passed) == tick)
        #expect(try tag(0, nil) == nil)
    }

    // The safety net of a CI round has the short text of the safety net, with a tip that names
    // the failed checks, and it needs the user like the other short texts.
    @Test func theCISafetyNetHasItsText() {
        #expect(
            RowText.claude(.unpushedCI)
                == label(
                    "Unpushed changes", .amber,
                    "Bifrost won't fix failing CI over changes that aren't on GitHub. Ask the "
                        + "agent to commit them, or discard them."))
        #expect(ClaudeState.unpushedCI.needsTheUser && ClaudeState.unpushedCI.waitsForUser)
    }

    // The states of the conflict and CI work, and a row whose only question is about failed CI,
    // have the texts, the colours and the tips of the plan. Only the question needs the user.
    @Test func theNewStatesHaveTheirTexts() {
        let failure =
            "The agent left conflict markers in a file, so Bifrost didn't push the merge. Choose "
            + "Resolve now to try again."
        let expected: [(ClaudeState, RowLabel)] = [
            (
                .resolvingConflicts,
                label(
                    "Resolving conflicts", .plain,
                    "The agent is resolving the merge conflicts with the base branch.")
            ),
            (
                .conflicts(nil),
                label(
                    "Has conflicts", .amber,
                    "This branch has conflicts with its base branch. Choose Resolve now to let the "
                        + "agent resolve them.")
            ),
            (.conflicts(failure), label("Has conflicts", .red, failure)),
            (.fixingCI, label("Fixing CI", .plain, "The agent is looking at the failed checks.")),
            (
                .retryingCI,
                label(
                    "Retrying CI", .dim,
                    "Bifrost re-ran the failed jobs and is waiting for the result.")
            ),
            (.proposals(proposals: 0, questions: 1), label("1 question pending", .amber)),
        ]
        for (state, label) in expected {
            #expect(RowText.claude(state) == label, "\(state)")
            let asks = if case .proposals = state { true } else { false }
            #expect(state.needsTheUser == asks, "\(state)")
        }
    }

    // The row says how many proposals and questions wait, naming only the kinds that are there,
    // in amber with no tip. It still needs the user, so it keeps the red box and its place at the
    // top.
    @Test func theRowCountsProposalsAndQuestions() {
        let expected: [(proposals: Int, questions: Int, text: String)] = [
            (3, 0, "3 proposals pending"), (1, 0, "1 proposal pending"),
            (2, 1, "2 proposals and 1 question pending"),
            (1, 2, "1 proposal and 2 questions pending"), (0, 1, "1 question pending"),
            (0, 2, "2 questions pending"),
        ]
        for (proposals, questions, text) in expected {
            let state = ClaudeState.proposals(proposals: proposals, questions: questions)
            #expect(RowText.claude(state) == label(text, .amber), "\(state)")
            #expect(state.needsTheUser && !state.waitsForUser, "\(state)")
        }
    }

    // The mark after the title of a My PRs row: running wins, then passed shows the tick, and a
    // failed count beside either is stale. Failed checks show the cross, no CI shows nothing.
    @Test func theChecksMarkFollowsTheStateOfCI() {
        let tick = label("\u{2713}", .green, "The checks passed.")
        #expect(RowText.checksMark(failed: 0, ci: .passed) == tick)
        #expect(RowText.checksMark(failed: 2, ci: .passed) == tick)
        #expect(RowText.checksMark(failed: 0, ci: .running) == RowText.ciRunningMark)
        #expect(RowText.checksMark(failed: 2, ci: .running) == RowText.ciRunningMark)
        #expect(
            RowText.checksMark(failed: 2, ci: .failing)
                == label("\u{2715}", .red, "2 checks failed"))
        #expect(RowText.checksMark(failed: 0, ci: .failing) == nil)
        #expect(RowText.checksMark(failed: 0, ci: nil) == nil)
        #expect(!RowText.passedMark.loader)
    }
}
