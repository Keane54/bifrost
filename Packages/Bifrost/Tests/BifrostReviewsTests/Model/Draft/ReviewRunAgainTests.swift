// A second review of a pull request: what it gets to know of the first one (EarlierFindings), and
// what's saved when it finds the same again (docs/behaviour/reviews.md, "A later review").
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("a review after another", .testTimeLimit)
struct ReviewRunAgainTests {
    private static let old = "    let two = 3"

    // The lines of the diff, with one more on top in a later version.
    private func diff(_ moved: Int = 0) -> String {
        """
        diff --git a/src/a.swift b/src/a.swift
        --- a/src/a.swift
        +++ b/src/a.swift
        @@ -10,2 +\(10 + moved),4 @@
             let one = 1
        +\(Self.old)
        +    let three = 3
             let four = 4
        """
    }

    private static let bug = ReviewData.finding(.bug, line: 11, body: "Off by one.", onDiff: true)
    private var bug: Finding { Self.bug }
    private let minor = ReviewData.finding(.minor, line: 12, body: "No test.", onDiff: true)
    private let nit = ReviewData.finding(.nit, line: 13, body: "Name it.", onDiff: true)

    private func run(_ id: String, _ findings: [Finding], moved: Int = 0) throws -> ReviewRun {
        let commit = try ReviewData.commit(moved == 0 ? ReviewData.oldHex : ReviewData.headHex)
        return ReviewRun(
            ReviewOutcome(
                recommendation: .requestChanges, reason: "why", note: "note", summary: "",
                findings: findings),
            id: id, commit: commit, at: Date(timeIntervalSince1970: 1_000), diff: diff(moved))
    }

    private func again(_ finding: Finding, _ id: String?, line: Int = 0, body: String? = nil)
        -> Finding
    {
        var new = finding
        new.earlier = id
        new.place?.line += line
        new.body = body ?? finding.body
        return new
    }

    private func comment(_ finding: String) throws -> DraftNote {
        DraftNote(
            anchor: Anchor(
                commit: try ReviewData.commit(), base: try ReviewData.commit(ReviewData.baseHex),
                place: FindingPlace(path: "src/a.swift", line: 11, side: .right), text: Self.old),
            text: "Mine.", finished: true, finding: finding)
    }

    private enum Did: CaseIterable { case nothing, edit, untick, dismiss, draft, sent }

    private func review(_ did: Did) throws -> SavedReview {
        var saved = SavedReview()
        saved.add(try run("one", [bug, minor]))
        switch did {
        case .nothing: break
        case .edit: saved.change(run: "one") { $0.edit("one-0", "My words.") }
        case .untick: saved.mark("one-0", .open)
        case .dismiss: saved.mark("one-0", .dismissed)
        case .draft, .sent:
            let note = try comment("one-0")
            saved.changeDraft { $0.comments = [note] }
            // What a sent draft leaves (SubmissionList).
            if did == .sent { saved.draft.comments = [] }
        }
        return saved
    }

    // MARK: - What the agent gets

    @Test func theAgentGetsWhatBecameOfEach() throws {
        let states = try Did.allCases.map { did in
            try review(did).earlierFindings.map(\.state)
        }
        expectEqual(
            states,
            [
                [.open, .open], [.open, .open], [.open, .open], [.dismissed, .open],
                [.draft, .open], [.sent, .open],
            ])
        // Never your own words.
        let one = try #require(try review(.edit).earlierFindings.first)
        #expect(one.id == "one-0" && one.finding == bug)
        expectEqual(one.commit, try ReviewData.commit(ReviewData.oldHex))
    }

    // One about the whole pull request goes in the draft's summary, and that can be sent too.
    @Test func whatIsInTheSummaryIsInYourDraftUntilItGoes() throws {
        var saved = SavedReview()
        saved.add(try run("one", [ReviewData.finding(.bug, body: "No goal.")]))
        saved.draft.summary = "No goal."
        saved.putInSummary("one-0")
        expectEqual(saved.earlierFindings.map(\.state), [.draft])
        saved.draft.summary = ""
        saved.summaryWent()
        expectEqual(saved.earlierFindings.map(\.state), [.sent])
    }

    // An open one that a later review doesn't have was fixed. A state of a later Bifrost says
    // nothing.
    @Test func onlyTheLastReviewHasOpenOnes() throws {
        var saved = try review(.nothing)
        saved.add(try run("two", [nit], moved: 1))
        saved.mark("one-1", .other("parked"))
        expectEqual(saved.earlierFindings.map(\.id), ["two-0"])
    }

    @Test func theNewestHundredGoAlong() throws {
        var saved = SavedReview()
        for id in ["one", "two", "three"] {
            saved.add(
                try run(
                    id, (0..<50).map { ReviewData.finding(.bug, body: "\(id) \($0)") }))
            for at in 0..<50 { saved.mark("\(id)-\(at)", .dismissed) }
        }
        let given = saved.earlierFindings
        #expect(given.count == 100 && given.first?.id == "three-0")
        #expect(!given.contains { $0.id.hasPrefix("one") })
    }

    // MARK: - What's saved when it's still there

    // It has moved and the agent has other words for it, so only the ID says that it's the same.
    @Test(arguments: [false, true])
    func anOpenOneKeepsWhatYouDid(_ isEdited: Bool) throws {
        var saved = try review(isEdited ? .edit : .untick)
        let new = again(bug, "one-0", line: 1, body: "One too many.")
        saved.add(try run("two", [nit, new], moved: 1))
        let two = try #require(saved.runs.last?.findings.last)
        #expect(two.finding.body == "One too many." && two.earlier == "one-0")
        expectEqual(two.edited, isEdited ? "My words." : nil)
        expectEqual(two.state, isEdited ? .included : .open)
        // Your words are in one place only.
        expectEqual(saved.earlierTexts(besides: saved.runs.last), [])
        let pr = try ReviewData.pr()
        expectEqual(SavedReview.read(ReviewData.json(saved.json(pr))), .review(saved))
    }

    @Test func aDismissedOneStaysDismissed() throws {
        var saved = try review(.dismiss)
        saved.change(run: "one") { $0.edit("one-0", "My words.") }
        saved.add(try run("two", [again(bug, "one-0"), minor], moved: 1))
        let two = try #require(saved.runs.last?.findings)
        expectEqual(two.map(\.state), [.dismissed, .included])
        // Bring back shows it as you had it.
        expectEqual(two[0].edited, "My words.")
        expectEqual(saved.earlierTexts(besides: saved.runs.last), [])
    }

    @Test(arguments: [true, false])
    func whatIsInYourDraftOrSentIsntThereTwice(_ isSent: Bool) throws {
        var saved = try review(isSent ? .sent : .draft)
        let before = saved
        saved.add(try run("two", [again(bug, "one-0"), nit], moved: 1))
        expectEqual(saved.runs.last?.findings.map(\.finding), [nit])
        #expect(saved.runs.first == before.runs.first && saved.draft == before.draft)
    }

    // Today's instructions don't know the IDs. The same words about the same code are enough, also
    // when a push has moved it, but not about other code.
    @Test func theSameWordsAreTheSameFinding() throws {
        var saved = try review(.dismiss)
        let moved = again(bug, nil, line: 1)
        saved.add(try run("two", [moved, again(bug, nil, line: 2)], moved: 1))
        expectEqual(saved.runs.last?.findings.map(\.state), [.dismissed, .included])
        expectEqual(saved.runs.last?.findings.map(\.earlier), ["one-0", nil])
    }

    // A sent one is a conversation on GitHub too, and the agent gets both. One that it gives again
    // from there is about no line and links the conversation, whatever words it has now. Another
    // conversation, or a problem beside this one, is still a finding.
    @Test(arguments: [bug.body, "My words."])
    func oneFromItsConversationIsntThereTwice(_ sent: String) throws {
        var saved = try review(.sent)
        let link = "https://github.com/owner/repo/pull/1#discussion_r1"
        func talk(_ link: String, _ line: Int?, _ text: String) -> ViewerThread {
            ViewerThread(
                path: "src/a.swift", line: line, isResolved: false, isOutdated: line == nil,
                url: link, comments: [ViewerThread.Comment(author: "user-v", body: text)])
        }
        var input = try ReviewData.input()
        input.earlierFindings = saved.earlierFindings
        // GitHub has no line for it once a push has changed the code.
        input.earlierThreads = [
            talk(link, sent == Self.bug.body ? nil : 11, sent), talk(link + "2", 40, "Yours."),
        ]
        let result = ReviewData.resultV2 {
            $0["findings"] = [
                ReviewData.item("bug", body: "The count is still one too high: \(link)."),
                ReviewData.item("minor", body: "Nobody answered \(link)2"),
                ReviewData.item("minor", line: 11, body: "A new one, unlike \(link)"),
            ]
        }
        let outcome = try ReviewResult.check(result, input: input).get()
        expectEqual(outcome.findings.map(\.earlier), ["one-0", nil, nil])
        saved.add(
            ReviewRun(
                outcome, id: "two", commit: try ReviewData.commit(),
                at: Date(timeIntervalSince1970: 2_000), diff: diff(1)))
        expectEqual(
            saved.runs.last?.findings.map(\.finding.body),
            ["Nobody answered \(link)2", "A new one, unlike \(link)"])
        expectEqual(saved.runs.last?.verdict, .requestChanges)
    }

    // The one that's named is that one, whatever else has its words.
    @Test func anIDCountsBeforeTheWords() throws {
        var saved = try review(.dismiss)
        saved.add(try run("two", [bug, again(bug, "one-0", body: "Still one too many.")]))
        expectEqual(saved.runs.last?.findings.map(\.earlier), [nil, "one-0"])
    }

    @Test func anIDThatNobodyKnowsIsNone() throws {
        var saved = try review(.dismiss)
        saved.add(try run("two", [again(nit, "x")]))
        let two = try #require(saved.runs.last?.findings.first)
        #expect(two.earlier == nil && two.state == .open)
    }

    // MARK: - A third review

    @Test func aThirdReviewKnowsWhatYouDismissedInTheFirst() throws {
        var saved = try review(.dismiss)
        saved.add(try run("two", [minor], moved: 1))
        #expect(saved.earlierFindings.contains { $0.id == "one-0" && $0.state == .dismissed })
        saved.add(try run("three", [again(bug, "one-0", body: "Still one too many.")]))
        expectEqual(saved.runs.last?.findings.map(\.state), [.dismissed])
    }

    // The newest copy is the one that counts, also for an agent that names the first.
    @Test(arguments: ["one-0", "two-0"])
    func whatYouBroughtBackStays(_ id: String) throws {
        var saved = try review(.dismiss)
        saved.add(try run("two", [again(bug, "one-0")], moved: 1))
        saved.mark("two-0", .open)
        #expect(saved.earlierFindings.map(\.id) == ["two-0"])
        expectEqual(saved.earlierFindings.map(\.state), [.open])
        saved.add(try run("three", [again(bug, id, line: 1)]))
        let three = try #require(saved.runs.last?.findings.first)
        #expect(three.state == .open && three.earlier == "two-0")
    }

    // MARK: - Rules

    private func by(_ rule: String, _ finding: Finding) -> Finding {
        var new = finding
        new.rule = rule
        return new
    }

    @Test func aRuleDismissesAllButABug() throws {
        var saved = SavedReview()
        let found = [by("r", bug), by("r", minor), by("gone", nit)]
        saved.add(try run("one", found), rules: ["r"])
        let one = try #require(saved.runs.last?.findings)
        expectEqual(one.map(\.state), [.included, .dismissed, .open])
        expectEqual(one.map(\.isByRule), [false, true, false])
        expectEqual(one.map(\.rule), ["r", "r", nil])
        // You haven't said anything about that one yourself, and the rule can go.
        expectEqual(saved.earlierFindings.map(\.id), ["one-0", "one-2"])
        let pr = try ReviewData.pr()
        expectEqual(SavedReview.read(ReviewData.json(saved.json(pr))), .review(saved))
        // Brought back it stays, although the rule still covers it.
        saved.mark("one-1", .open)
        saved.add(try run("two", [by("r", again(minor, "one-1"))], moved: 1), rules: ["r"])
        expectEqual(saved.runs.last?.findings.map(\.state), [.open])
    }

    // Update findings goes by the rules there are by then, but not for one you've changed.
    @Test func anUpdateGoesByTheRulesOfNow() throws {
        let found = [by("r", minor), nit]
        var saved = SavedReview()
        saved.add(try run("one", found), rules: ["r"])
        saved.update("one", with: try run("update", found))
        expectEqual(saved.runs.last?.findings.map(\.state), [.open, .open])
        saved.change(run: "one") { $0.edit("one-1", "My words.") }
        let covered = [by("r", minor), by("r", nit)]
        saved.update("one", with: try run("update", covered), rules: ["r"])
        expectEqual(saved.runs.last?.findings.map(\.state), [.dismissed, .open])
        expectEqual(saved.runs.last?.findings.map(\.edited), [nil, "My words."])
    }

    // MARK: - Update findings after it

    // The session still has the IDs that its review started with.
    @Test func anUpdateKnowsThemToo() throws {
        var saved = try review(.edit)
        saved.mark("one-1", .dismissed)
        saved.add(try run("two", [again(bug, "one-0"), again(minor, "one-1")], moved: 1))
        let before = try #require(saved.runs.last)
        let same = [
            again(bug, "one-0", body: "Say it so."), again(minor, "one-1", body: "Test it."),
        ]
        saved.update("two", with: try run("update", same, moved: 1))
        expectEqual(saved.runs.last?.findings, before.findings)
    }

    // The agent left these out at first, and now it names them after all.
    @Test func anUpdateSortsWhatIsNewToTheReview() throws {
        var saved = try review(.edit)
        saved.mark("one-1", .dismissed)
        saved.add(try run("two", [nit], moved: 1))
        let new = [again(bug, "one-0"), again(minor, "one-1"), again(nit, "x", body: "More.")]
        saved.update("two", with: try run("update", new, moved: 1))
        let two = try #require(saved.runs.last?.findings)
        expectEqual(two.map(\.state), [.included, .dismissed, .open])
        expectEqual(two.map(\.edited), ["My words.", nil, nil])
        expectEqual(two.map(\.earlier), ["one-0", "one-1", nil])
        // The crash between the save and the mark does the same step again.
        let once = saved
        saved.update("two", with: try run("update", new, moved: 1))
        expectEqual(saved.runs.map(\.findings), once.runs.map(\.findings))
    }
}
