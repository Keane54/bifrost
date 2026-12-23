import Foundation
import Testing

// The points of Overview: what the row's reasons become, and what's joined because the data says
// that it belongs together.
@testable import BifrostReviews
@testable import BifrostWindows

struct OverviewPointTests {
    private static let start = Date(timeIntervalSince1970: 1_000_000)

    private func node(_ text: String) throws -> NodeID { try #require(NodeID(text)) }

    private func facts(_ reasons: [PRReason]) throws -> OverviewFacts {
        OverviewFacts(
            row: PRQueueRow(
                id: try #require(PRKey(text: "Owner/repo#1")), group: .needsAttention, title: "A",
                author: "user-a", isYours: true, isDraft: false, reason: reasons[0],
                others: Array(reasons.dropFirst()), mark: nil, isWorking: false, actions: []))
    }

    private func talk(
        _ id: String, line: Int, at: Double = 10, text: String = "Why?"
    ) throws -> OverviewFacts.Talk {
        let place = FindingPlace(path: "a/File.swift", line: line, side: .right)
        return OverviewFacts.Talk(
            id: try node(id),
            talk: PRText.Talk(
                id: id, conversation: try node(id), place: "File.swift:\(line)",
                said: [
                    PRText.Talk.Said(
                        id: "c\(id)", author: "user-b", at: Self.start.addingTimeInterval(at),
                        typed: text)
                ]), place: place, commit: try commit("a"))
    }

    private func commit(_ digit: Character) throws -> CommitID {
        try #require(CommitID(String(repeating: digit, count: 40)))
    }

    private func finding(
        _ id: String, _ lines: ClosedRange<Int>, side: DiffSide = .right,
        commit digit: Character = "a"
    ) throws -> OverviewFacts.Finding {
        OverviewFacts.Finding(
            id: id, text: "Leaks",
            place: FindingPlace(
                path: "a/File.swift", line: lines.upperBound, side: side,
                startLine: lines.lowerBound), commit: try commit(digit))
    }

    private func fix(_ item: NodeID, _ commit: Character) throws -> OverviewFacts.Fix {
        OverviewFacts.Fix(
            id: .item(item), item: item,
            commit: try self.commit(commit),
            state: "Fix ready", title: "Look again")
    }

    private var words: PRReason {
        var reason = PRReason("user-b commented", at: Self.start, step: .reply, about: .words)
        reason.seen = Self.start.addingTimeInterval(5)
        return reason
    }

    @Test func aConversationAndItsFixAreOnePoint() throws {
        var facts = try facts([words])
        facts.talks = [try talk("T_1", line: 12), try talk("T_2", line: 40, at: 1)]
        facts.fixes = [try fix(try node("T_1"), "a")]
        let points = OverviewPoints.all(facts)
        #expect(points.map(\.name) == ["user-b commented", "user-b commented"])
        #expect(points[0].lines.map(\.name) == ["Fix ready"])
        #expect(points[0].button == "View fix" && points[1].button == "View")
        // Only what came after you last looked is new.
        #expect(points.map(\.isNew) == [true, false])
        #expect(points[1].text == "\u{201c}Why?\u{201d}")
    }

    // Two remarks on the same lines, each with a fix of its own.
    @Test func everyFixOfAPointHasItsLine() throws {
        var facts = try facts([words])
        facts.talks = [try talk("T_1", line: 12), try talk("T_2", line: 12, at: 1)]
        facts.fixes = [try fix(try node("T_1"), "a"), try fix(try node("T_2"), "b")]
        let points = OverviewPoints.all(facts)
        #expect(points.count == 1)
        #expect(
            points[0].lines.map(\.goal) == [
                .conversation(try node("T_2")), .fix(.item(try node("T_1"))),
                .fix(.item(try node("T_2"))),
            ])
    }

    // They'd be rows with nothing to do.
    @Test func whatNeedsNothingIsAWordMoreAboutTheRequest() throws {
        var facts = try facts([
            PRReason("Re-review requested", at: Self.start, step: .reReview),
            PRReason("New commits since agent review", about: .commits),
            PRReason("Approved by others"),
        ])
        facts.filesLeft = "3 files remaining"
        let points = OverviewPoints.all(facts)
        #expect(points.count == 1 && points[0].button == "Review")
        #expect(
            points[0].text == "3 files remaining \u{00b7} New commits since agent review \u{00b7} "
                + "Approved by others")
        // The new commits have a point of their own, so it isn't said twice.
        facts.commits = NewCommits(count: 2)
        #expect(
            OverviewPoints.all(facts)[0].text == "3 files remaining \u{00b7} Approved by others")
        // Without a request it's all there is to say.
        #expect(
            OverviewPoints.all(try self.facts([PRReason("Checks running")])).map(\.name) == [
                "Checks running"
            ])
    }

    @Test func aCommentIsOneLineOfItsOwnWords() {
        let text = """
            > Can we drop this?

            No, **it's used** by [the export](https://example.com/a).
            ```suggestion
            let a = 1
            ```
            - `retry` too
            """
        #expect(OverviewPoints.line(text) == "No, it's used by the export. retry too")
        #expect(OverviewPoints.line("```\nlet a = 1\n```") == "let a = 1")
        #expect(OverviewPoints.title("**Leaks**\n\nIt's never closed.") == "Leaks")
        // An answer by mail has all of what it answers over it.
        let quote = String(repeating: "> a long quote\n", count: 200)
        #expect(OverviewPoints.line("\(quote)\nMy *own* words") == "My *own* words")
        #expect(OverviewPoints.line(quote).hasPrefix("> a long quote"))
    }

    // It's made for every comment, each time the list is drawn.
    @Test(arguments: ["[", "[](", "![a](", "[a]", "```", "> a\n", "\n", "- ", "**", "`"])
    func aHostileCommentIsOneLineInTime(_ part: String) {
        let text = String(repeating: part, count: 60_000 / part.count)
        #expect(ContinuousClock().measure { _ = OverviewPoints.line(text) } < .seconds(1))
    }

    // Close by isn't enough, and neither is another side of the same line.
    @Test func onlyTheSameLinesJoinARemarkAndAFinding() throws {
        var facts = try facts([words])
        facts.talks = [try talk("T_1", line: 12)]
        facts.findings = [
            try finding("one", 10...14), try finding("two", 13...13),
            try finding("three", 12...12, side: .left),
        ]
        var points = OverviewPoints.all(facts)
        // The first covers the lines of the second as well.
        #expect(points[0].lines.map(\.goal) == [.finding("one"), .finding("two")])
        #expect(points[1].name == "1 finding" && points[1].goal == .finding("three"))
        facts.findings.removeFirst()
        points = OverviewPoints.all(facts)
        #expect(points[0].lines.isEmpty && points[1].name == "2 findings")
        #expect(points[1].goal == .findings)
    }

    // After a push the same number can be another line. And one that shares its lines isn't
    // answered by it: the comment keeps its author, its place and its own button.
    @Test func linesAreOnlyTheSameInOneCommit() throws {
        var facts = try facts([words])
        facts.talks = [try talk("T_1", line: 12)]
        facts.findings = [try finding("one", 12...12, commit: "b")]
        #expect(OverviewPoints.all(facts).map(\.lines.count) == [0, 0])
        facts.findings = [try finding("one", 12...12)]
        let points = OverviewPoints.all(facts)
        #expect(points.count == 1 && points[0].lines.map(\.goal) == [.finding("one")])
        #expect(points[0].name == "user-b commented" && points[0].place == "File.swift:12")
        #expect(points[0].goal == .conversation(try node("T_1")))
    }

    @Test func theChecksAndTheirFixAreOnePoint() throws {
        var facts = try facts([
            PRReason("2 checks failed", step: .fix, isBad: true, about: .checks), words,
        ])
        facts.talks = [try talk("T_1", line: 12)]
        facts.failed = ["lint", "tests"]
        facts.fixes = [try fix(CIHold.item, "a")]
        var points = OverviewPoints.all(facts)
        #expect(points.map(\.name) == ["2 checks failed", "user-b commented"])
        #expect(points[0].text == "lint and tests" && points[0].button == "View fix")
        facts.optional = ["lint"]
        #expect(OverviewPoints.all(facts)[0].text == "tests, and lint (optional)")
        // The same commit answers the comment too, so then all of it is one thing.
        facts.fixes.append(try fix(try node("T_1"), "a"))
        points = OverviewPoints.all(facts)
        #expect(points.count == 1)
        #expect(points[0].lines.map(\.name) == ["user-b commented", "Fix ready"])
    }

    // Until GitHub has answered the row's own words are all there is, and nothing's left out.
    @Test func whatIsNotThereYetKeepsTheWordsOfTheRow() throws {
        let checks = PRReason("lint failed", step: .fix, isBad: true, about: .checks)
        let points = OverviewPoints.all(try facts([checks, words]))
        #expect(points.map(\.name) == ["lint failed", "user-b commented"])
        #expect(points[0].goal == .checks && points[1].goal == nil)
        // Once it has, a comment that's been answered since is gone.
        var answered = try facts([words])
        answered.talks = []
        #expect(OverviewPoints.all(answered).isEmpty)
    }

    @Test func aRequestHasOneButton() throws {
        var facts = try facts([
            PRReason("Pending review on GitHub", step: .review),
            PRReason("Re-review requested", step: .reReview),
        ])
        facts.filesLeft = "9 files remaining since your review"
        facts.hasStarted = true
        let points = OverviewPoints.all(facts)
        #expect(points.map(\.button) == ["Resume review"])
        #expect(
            points[0].text == "9 files remaining since your review \u{00b7} Re-review requested")
    }

    // Nothing leaves you without a way on.
    @Test func aRequestForChangesSaysWhoAndWhat() throws {
        var facts = try facts([
            PRReason("Changes requested", at: Self.start, step: .fix, about: .changes)
        ])
        #expect(OverviewPoints.all(facts)[0].button == "Open on GitHub")
        facts.changes = [
            .init(id: "R_1", author: "user-b", at: Self.start, text: "Please **split** it."),
            .init(
                id: "R_2", author: "user-c", at: Self.start, text: "",
                conversation: try node("T_1")),
            .init(id: "R_3", author: "user-d", at: Self.start, text: ""),
        ]
        let points = OverviewPoints.all(facts)
        #expect(points[0].name == "user-b requested changes")
        #expect(points[0].text == "\u{201c}Please split it.\u{201d}")
        #expect(
            points.map(\.goal) == [.comment("R_1"), .conversation(try node("T_1")), .github])
        #expect(points.map(\.button) == ["View", "View", "Open on GitHub"])
    }

    // The new window has no place for them, so the main one opens.
    @Test func anAgentsQuestionIsAnsweredInTheMainWindow() throws {
        var facts = try facts([
            PRReason("1 question for you", step: .reply, about: .questions),
            PRReason("Input needed", step: .reply, about: .input),
        ])
        #expect(OverviewPoints.all(facts).map(\.button) == [nil, nil])
        facts.canAnswer = true
        facts.hasSession = true
        let points = OverviewPoints.all(facts)
        #expect(points.map(\.button) == ["Answer", "Open session"])
        #expect(points.map(\.goal) == [.questions, .session])
    }

    @Test func whatIsReadySaysSoFirst() throws {
        let points = OverviewPoints.all(
            try facts([PRReason("Approved by user-b", at: Self.start, step: .merge)]))
        #expect(points[0].name == "Ready to merge" && points[0].text == "Approved by user-b")
    }

    @Test func whatWasPushedIsRightAfterTheRequest() throws {
        var facts = try facts([
            PRReason("Re-review requested", step: .reReview),
            PRReason("lint failed", step: .fix, isBad: true, about: .checks),
        ])
        facts.commits = NewCommits(count: 2, titles: ["One", "Two"], at: Self.start)
        var points = OverviewPoints.all(facts)
        #expect(points.map(\.name) == ["Re-review requested", "2 new commits", "lint failed"])
        #expect(points[1].text == "One \u{00b7} Two" && points[1].goal == .sinceReview)
        facts.commits = NewCommits(count: 1)
        #expect(OverviewPoints.all(facts)[1].name == "1 new commit")
        // Your commit isn't in the branch any more, and without a request it's the last.
        facts.row.reason = PRReason("Checks running")
        facts.commits = NewCommits()
        points = OverviewPoints.all(facts)
        #expect(points.last?.name == "New commits since your review")
        #expect(points.last?.text == nil)
    }

    @Test func theFilesAreCountedByTheirTopFolder() {
        func row(_ path: String, viewed: Bool = false) -> FileList.Row {
            FileList.Row(
                file: ChangedFile(path: path, old: "1", new: "2"), part: .source,
                viewed: viewed ? .yes : .no, added: 2, removed: 1)
        }
        let counts = FolderCount.all([
            row("b/one.swift", viewed: true), row("top.swift"), row("b/c/two.swift"),
        ])
        #expect(counts.map(\.folder) == ["b", nil])
        #expect(counts[0].files == 2 && counts[0].viewed == 1 && counts[0].added == 4)
        #expect(counts[0].first == "b/one.swift")
    }
}
