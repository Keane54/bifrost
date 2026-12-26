import BifrostTestSupport
import Foundation
import Testing

// The points of Overview: what the row's reasons become, and what's joined because the data says
// that it belongs together.
@testable import BifrostReviews
@testable import BifrostReviewsUI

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
        expectEqual(points.map(\.name), ["user-b commented", "user-b commented"])
        expectEqual(points[0].lines.map(\.name), ["Fix ready"])
        #expect(points[0].button == "View fix" && points[1].button == "View")
        // Only what came after you last looked is new.
        expectEqual(points.map(\.isNew), [true, false])
        expectEqual(points[1].text, "\u{201c}Why?\u{201d}")
    }

    private func said(
        _ id: String, _ author: String, at: Double, line: Int, isAnswer: Bool = true
    ) throws -> OverviewFacts.Talk {
        var talk = try talk(id, line: line, at: at, text: "Why \(id)?")
        talk.talk.said[0].author = author
        talk.isAnswer = isAnswer
        return talk
    }

    private func comment(_ id: String, _ author: String, at: Double) -> PRText.Talk.Said {
        PRText.Talk.Said(
            id: id, author: author, at: Self.start.addingTimeInterval(at), typed: "And?")
    }

    // What people said is one line from two on, with the newest first, and each still leads to its
    // own place.
    @Test func severalRepliesAreOneLine() throws {
        var facts = try facts([words])
        facts.talks = [try said("T_1", "user-b", at: 10, line: 12)]
        expectEqual(OverviewPoints.all(facts).map(\.name), ["user-b replied"])
        #expect(OverviewPoints.all(facts)[0].fold == nil)
        facts.talks?.append(try said("T_2", "user-b", at: 20, line: 40))
        var points = OverviewPoints.all(facts)
        expectEqual(points.map(\.name), ["2 new replies"])
        #expect(points[0].text == "From user-b" && points[0].fold == .said)
        expectEqual(points[0].at, Self.start.addingTimeInterval(20))
        expectEqual(points[0].goal, .conversation(try node("T_2")))
        expectEqual(points[0].said.map(\.id), ["T_2", "T_1"])
        expectEqual(points[0].said[1].place, "File.swift:12")
        expectEqual(points[0].said[1].text, "\u{201c}Why T_1?\u{201d}")
        expectEqual(points[0].said[1].goal, .conversation(try node("T_1")))
        // One on the same lines, and a comment on the whole that nobody answered.
        facts.talks?.append(try said("T_3", "user-c", at: 15, line: 40))
        points = OverviewPoints.all(facts)
        expectEqual(points.map(\.name), ["3 new replies"])
        expectEqual(points[0].text, "From user-b and user-c")
        facts.comments = [comment("C_1", "user-d", at: 30)]
        points = OverviewPoints.all(facts)
        expectEqual(points.map(\.name), ["4 new comments"])
        expectEqual(points[0].text, "From user-d and 2 others")
        #expect(points[0].goal == .comment("C_1") && points[0].said[0].place == nil)
        // A finding on its lines goes with it.
        facts.findings = [try finding("F1", 12...12)]
        points = OverviewPoints.all(facts)
        expectEqual(points.map(\.name), ["4 new comments"])
        expectEqual(points[0].said.last?.lines.map(\.goal), [.finding("F1")])
        // One with a fix, or one you're answering, is a point of its own.
        facts.fixes = [try fix(try node("T_2"), "a")]
        points = OverviewPoints.all(facts)
        #expect(points.map(\.button).contains("View fix"))
        #expect(points.map(\.name).contains { $0.hasSuffix(" new comments") })
        facts.fixes = []
        facts.talks?[1].isDrafted = true
        points = OverviewPoints.all(facts)
        #expect(points.map(\.button).contains("Continue reply"))
    }

    @Test func everyCommentThatWaitsIsThere() throws {
        var facts = try facts([words])
        facts.talks = []
        facts.comments = [comment("C_2", "user-c", at: 20), comment("C_1", "user-b", at: 10)]
        let points = OverviewPoints.all(facts)
        expectEqual(points.map(\.name), ["2 new comments"])
        expectEqual(points[0].said.map(\.goal), [.comment("C_2"), .comment("C_1")])
    }

    // The list knows of something the page couldn't read. It leads to GitHub until it could.
    @Test func whatOnlyTheListKnowsOfIsThere() throws {
        var facts = try facts([words])
        facts.talks = [try talk("T_1", line: 12, at: -10)]
        facts.hasAllTalk = false
        var points = OverviewPoints.all(facts)
        expectEqual(points.map(\.goal), [.github, .conversation(try node("T_1"))])
        #expect(points[0].name == "user-b commented" && points[0].button == "Open on GitHub")
        // It's among what was read, or everything was read and it's been answered.
        facts.talks = [try talk("T_1", line: 12, at: 0)]
        expectEqual(OverviewPoints.all(facts).map(\.goal), [.conversation(try node("T_1"))])
        facts.talks = []
        facts.hasAllTalk = true
        points = OverviewPoints.all(facts)
        #expect(points.isEmpty)
    }

    // Two remarks on the same lines, each with a fix of its own.
    @Test func everyFixOfAPointHasItsLine() throws {
        var facts = try facts([words])
        facts.talks = [try talk("T_1", line: 12), try talk("T_2", line: 12, at: 1)]
        facts.fixes = [try fix(try node("T_1"), "a"), try fix(try node("T_2"), "b")]
        let points = OverviewPoints.all(facts)
        expectEqual(points.count, 1)
        expectEqual(
            points[0].lines.map(\.goal),
            [
                .conversation(try node("T_2")), .fix(.item(try node("T_1"))),
                .fix(.item(try node("T_2"))),
            ])
    }

    // They'd be rows with nothing to do.
    @Test func whatNeedsNothingIsAWordMoreAboutTheRequest() throws {
        var facts = try facts([
            PRReason("Re-review requested", at: Self.start, step: .reReview),
            PRReason("New commits since Huginn\u{2019}s review", about: .commits),
            PRReason("Approved by others"),
        ])
        facts.filesLeft = "3 files remaining"
        let points = OverviewPoints.all(facts)
        #expect(points.count == 1 && points[0].button == "Review")
        expectEqual(
            points[0].text,
            "3 files remaining \u{00b7} New commits since Huginn\u{2019}s review \u{00b7} "
                + "Approved by others")
        // The new commits have a point of their own, so it isn't said twice.
        facts.commits = try Workspace.newCommits(["One", "Two"])
        expectEqual(
            OverviewPoints.all(facts)[0].text, "3 files remaining \u{00b7} Approved by others")
        // Without a request it's all there is to say.
        expectEqual(
            OverviewPoints.all(try self.facts([PRReason("Checks running")])).map(\.name),
            [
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
        expectEqual(OverviewPoints.line(text), "No, it's used by the export. retry too")
        expectEqual(OverviewPoints.line("```\nlet a = 1\n```"), "let a = 1")
        expectEqual(OverviewPoints.title("**Leaks**\n\nIt's never closed."), "Leaks")
        // An answer by mail has all of what it answers over it.
        let quote = String(repeating: "> a long quote\n", count: 200)
        expectEqual(OverviewPoints.line("\(quote)\nMy *own* words"), "My *own* words")
        #expect(OverviewPoints.line(quote).hasPrefix("> a long quote"))
    }

    // It's made for every comment, each time the list is drawn.
    @Test(arguments: ["[", "[](", "![a](", "[a]", "```", "> a\n", "\n", "- ", "**", "`"])
    func aHostileCommentIsOneLineInTime(_ part: String) {
        let text = String(repeating: part, count: 60_000 / part.count)
        #expect(threadTime { _ = OverviewPoints.line(text) } < .seconds(1))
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
        expectEqual(points[0].lines.map(\.goal), [.finding("one"), .finding("two")])
        #expect(points[1].name == "1 finding" && points[1].goal == .finding("three"))
        facts.findings.removeFirst()
        points = OverviewPoints.all(facts)
        #expect(points[0].lines.isEmpty && points[1].name == "2 findings")
        expectEqual(points[1].goal, .findings)
    }

    // After a push the same number can be another line. And one that shares its lines isn't
    // answered by it: the comment keeps its author, its place and its own button.
    @Test func linesAreOnlyTheSameInOneCommit() throws {
        var facts = try facts([words])
        facts.talks = [try talk("T_1", line: 12)]
        facts.findings = [try finding("one", 12...12, commit: "b")]
        expectEqual(OverviewPoints.all(facts).map(\.lines.count), [0, 0])
        facts.findings = [try finding("one", 12...12)]
        let points = OverviewPoints.all(facts)
        #expect(points.count == 1 && points[0].lines.map(\.goal) == [.finding("one")])
        #expect(points[0].name == "user-b commented" && points[0].place == "File.swift:12")
        expectEqual(points[0].goal, .conversation(try node("T_1")))
    }

    @Test func theChecksAndTheirFixAreOnePoint() throws {
        var facts = try facts([
            PRReason("2 checks failed", step: .fix, isBad: true, about: .checks), words,
        ])
        facts.talks = [try talk("T_1", line: 12)]
        facts.failed = ["lint", "tests"]
        facts.fixes = [try fix(CIHold.item, "a")]
        var points = OverviewPoints.all(facts)
        expectEqual(points.map(\.name), ["2 checks failed", "user-b commented"])
        #expect(points[0].text == "lint and tests" && points[0].button == "View fix")
        facts.optional = ["lint"]
        expectEqual(OverviewPoints.all(facts)[0].text, "tests, and lint (optional)")
        // The same commit answers the comment too, so then all of it is one thing.
        facts.fixes.append(try fix(try node("T_1"), "a"))
        points = OverviewPoints.all(facts)
        expectEqual(points.count, 1)
        expectEqual(points[0].lines.map(\.name), ["user-b commented", "Fix ready"])
    }

    // Until GitHub has answered the row's own words are all there is, and nothing's left out.
    @Test func whatIsNotThereYetKeepsTheWordsOfTheRow() throws {
        let checks = PRReason("lint failed", step: .fix, isBad: true, about: .checks)
        let points = OverviewPoints.all(try facts([checks, words]))
        expectEqual(points.map(\.name), ["lint failed", "user-b commented"])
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
        expectEqual(points.map(\.button), ["Resume review"])
        expectEqual(
            points[0].text, "9 files remaining since your review \u{00b7} Re-review requested")
    }

    // Nothing leaves you without a way on.
    @Test func aRequestForChangesSaysWhoAndWhat() throws {
        var facts = try facts([
            PRReason("Changes requested", at: Self.start, step: .fix, about: .changes)
        ])
        expectEqual(OverviewPoints.all(facts)[0].button, "Open on GitHub")
        facts.changes = [
            .init(id: "R_1", author: "user-b", at: Self.start, text: "Please **split** it."),
            .init(
                id: "R_2", author: "user-c", at: Self.start, text: "",
                conversation: try node("T_1")),
            .init(id: "R_3", author: "user-d", at: Self.start, text: ""),
        ]
        let points = OverviewPoints.all(facts)
        expectEqual(points[0].name, "user-b requested changes")
        expectEqual(points[0].text, "\u{201c}Please split it.\u{201d}")
        expectEqual(
            points.map(\.goal), [.comment("R_1"), .conversation(try node("T_1")), .github])
        expectEqual(points.map(\.button), ["View", "View", "Open on GitHub"])
    }

    // After a push there's a way to ask again, but not while a conversation of theirs is open. What
    // they wrote is cut off here, so there's still a way to all of it.
    @Test(arguments: [false, true], [false, true])
    func aRequestForChangesEndsWithAskingAgain(_ canAsk: Bool, _ isOpen: Bool) throws {
        var facts = try facts([
            PRReason("Changes requested", at: Self.start, step: .fix, about: .changes)
        ])
        let conversation = isOpen ? try node("T_1") : nil
        facts.changes = [
            .init(
                id: "R_1", author: "user-b", at: Self.start, text: "Please split it.",
                conversation: conversation, canAsk: canAsk),
            .init(
                id: "R_2", author: "user-c", at: Self.start, text: "", conversation: conversation,
                canAsk: canAsk),
        ]
        let points = OverviewPoints.all(facts)
        let asks = canAsk && !isOpen
        expectEqual(points.map { $0.goal == .requestReview }, [asks, asks])
        expectEqual(points[0].goal, asks ? .requestReview : .comment("R_1"))
        expectEqual(points[0].placeGoal, asks ? .comment("R_1") : nil)
        #expect(points[1].place == nil && points[1].placeGoal == nil)
    }

    // It's under the comment it's for, and on its own when that isn't waiting for you.
    @Test func aReplyThatIsReadyLeadsToItsBox() throws {
        var facts = try facts([words, PRReason("2 replies ready", about: .replies)])
        facts.talks = [try talk("T_1", line: 12)]
        facts.held = try ["T_1", "T_2"].map {
            OverviewFacts.Held(
                id: .item(try node($0)), item: try node($0), isReply: true, state: "Reply ready",
                text: "It's on purpose.")
        }
        let (one, other) = (CardID.item(try node("T_1")), CardID.item(try node("T_2")))
        var points = OverviewPoints.all(facts)
        expectEqual(points.map(\.name), ["user-b commented", "Reply ready"])
        #expect(points[0].lines.map(\.goal) == [.held(one)] && points[0].said.isEmpty)
        expectEqual(points.map(\.goal), [.held(one), .held(other)])
        expectEqual(points.map(\.button), ["View reply", "View reply"])
        // The strip says it about the one on its own.
        facts.agent = [.replies]
        points = OverviewPoints.all(facts)
        #expect(points.map(\.name) == ["user-b commented"] && points[0].lines.count == 1)
        // What you've started to write there comes first.
        facts.talks?[0].isDrafted = true
        points = OverviewPoints.all(facts)
        #expect(points[0].button == "Continue reply" && points[0].lines[0].goal == .held(one))
    }

    // The new window has no place for them, so the main one opens.
    @Test func anAgentsQuestionIsAnsweredInTheMainWindow() throws {
        var facts = try facts([
            PRReason("1 question", step: .reply, about: .questions),
            PRReason("Requires attention", step: .reply, about: .input),
        ])
        expectEqual(OverviewPoints.all(facts).map(\.button), [nil, nil])
        facts.canAnswer = true
        facts.hasSession = true
        let points = OverviewPoints.all(facts)
        expectEqual(points.map(\.button), ["Answer", "Open session"])
        expectEqual(points.map(\.goal), [.questions, .session])
    }

    @Test func whatIsReadySaysSoFirst() throws {
        let points = OverviewPoints.all(
            try facts([PRReason("Approved by user-b", at: Self.start, step: .merge)]))
        #expect(points[0].name == "Ready to merge" && points[0].text == "Approved by user-b")
        // Nobody has said it can be merged from here.
        #expect(points[0].button == "Open on GitHub" && points[0].goal == .github)
    }

    @Test func whatWasPushedIsRightAfterTheRequest() throws {
        var facts = try facts([
            PRReason("Re-review requested", step: .reReview),
            PRReason("lint failed", step: .fix, isBad: true, about: .checks),
        ])
        facts.commits = try Workspace.newCommits(["One", "Two"])
        var points = OverviewPoints.all(facts)
        expectEqual(points.map(\.name), ["Re-review requested", "2 new commits", "lint failed"])
        #expect(points[1].button == "Review all 2" && points[1].goal == .sinceReview)
        #expect(points[1].commits == facts.commits && points[1].text == nil)
        facts.commits = try Workspace.newCommits(["One"])
        expectEqual(OverviewPoints.all(facts)[1].name, "1 new commit")
        expectEqual(OverviewPoints.all(facts)[1].button, "View")
        // A force-push put these in the place of the others.
        facts.commits = try Workspace.newCommits(["One", "Two"], isReplaced: true)
        points = OverviewPoints.all(facts)
        expectEqual(points[1].name, "Commits replaced since your review")
        expectEqual(points[1].text, CommitText.replaced)
        expectEqual(points[1].button, "What\u{2019}s different")
        // The commit you reviewed is gone from GitHub, and without a request it's the last.
        facts.row.reason = PRReason("Checks running")
        facts.commits = NewCommits()
        points = OverviewPoints.all(facts)
        expectEqual(points.last?.name, "New commits since your review")
        #expect(points.last?.text == nil && points.last?.button == "View")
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
        expectEqual(counts.map(\.folder), ["b", nil])
        #expect(counts[0].files == 2 && counts[0].viewed == 1 && counts[0].added == 4)
        expectEqual(counts[0].first, "b/c/two.swift")
        let viewed = [row("b/one.swift", viewed: true), row("b/c/two.swift", viewed: true)]
        expectEqual(FolderCount.all(viewed).map(\.first), ["b/one.swift"])
    }

    // MARK: - The line about a comment

    private static let lines: [(String, String)] = [
        ("<strong>1 open issue</strong><br>in <code>a.ts</code>", "1 open issue in a.ts"),
        ("<p>a</p><p>b &amp; c</p>", "a b & c"), ("<script>alert(1)</script>Hi", "Hi"),
        ("List<String> x < y", "List<String> x < y"), ("`<b>` is bold", "<b> is bold"),
        ("a <script> b", "a <script> b"), ("<!-- a -->b", "b"),
    ]

    @Test(arguments: Self.lines)
    func aLineHasNoTags(_ text: String, _ line: String) {
        expectEqual(OverviewPoints.line(text), line)
    }

    @Test(.testTimeLimit, arguments: HostileHTML.texts(8).indices)
    func theLineOfHostileHTMLIsReadInTime(_ number: Int) {
        let text = HostileHTML.texts(60_000)[number]
        #expect(threadTime { _ = OverviewPoints.line(text) } < .seconds(1))
    }
}
