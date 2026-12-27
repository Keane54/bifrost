// Where you end up when something takes you to a conversation, a finding or a comment of yours. The
// window is a real one with its real layout, so these measure what a person would see.
import AppKit
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

@Suite("landing on a comment", .testTimeLimit, .tags(.window))
@MainActor
struct LandingTests {
    private nonisolated static let short = "Why is this one here?"
    private nonisolated static let medium = (1...9).map { "Paragraph \($0) of a comment." }
        .joined(separator: "\n\n")
    private nonisolated static let long = (1...60).map { "Paragraph \($0) of a long comment." }
        .joined(separator: "\n\n")

    // Files whose lines only come once they may.
    @MainActor
    private final class Gate {
        var held: Set<String> = []
    }

    private let gate = Gate()

    private static func path(_ file: Int) -> String { "Sources/File\(file).swift" }

    private static func thread(
        _ id: String, _ file: Int, line: Int?, _ body: String, isResolved: Bool = false
    ) throws -> FullThread {
        FullThread(
            thread: PRThread(
                id: try #require(NodeID(id)), resolved: isResolved, path: path(file), line: line,
                comments: [
                    PRComment(
                        id: try #require(NodeID("C\(id)")), databaseID: 1,
                        author: Author(login: "user-b", isBot: false, association: .member),
                        body: body, createdAt: Workspace.now)
                ]), isOutdated: line == nil, diffHunk: "@@ -1 +3 @@\n+a", viewerCanReply: true,
            side: .right, viewerCanResolve: true)
    }

    private func workspace(_ threads: [FullThread], lines: Int = 200) throws -> Workspace {
        let workspace = try Workspace()
        workspace.files = 12
        workspace.talk.threads = threads
        workspace.links.diff = { [gate] _, file, _ in
            while gate.held.contains(file.path) { try await Task.sleep(for: .milliseconds(5)) }
            return try Workspace.diff(lines)
        }
        return workspace
    }

    private struct Landing: CustomStringConvertible {
        var lines: Range<Double>
        var row: Double
        var card: Range<Double>
        var clear: Range<Double>

        // The card is whole with its lines above it. One that's too high for that starts at the
        // top, with as many of its lines above it as there's room for, and always the last one.
        var isRight: Bool {
            let room = clear.upperBound - clear.lowerBound
            let line = lines.upperBound - row
            guard line >= clear.lowerBound - 0.5 else { return false }
            if card.upperBound - lines.lowerBound <= room {
                return lines.lowerBound >= clear.lowerBound - 0.5
                    && card.upperBound <= clear.upperBound + 0.5
            }
            if card.upperBound - line <= room { return card.upperBound <= clear.upperBound + 0.5 }
            return card.lowerBound <= clear.lowerBound + 4 * row
        }
        var description: String { "lines \(lines) card \(card) clear \(clear)" }
    }

    private func landing(_ card: String, _ place: FindingPlace, in review: ReviewWindow) throws
        -> Landing
    {
        // Not required in one go, as a failure would print the whole window.
        let found = review.code
        let code = try #require(found)
        let rows = code.rows
        let first = LinePlace(
            path: place.path, side: place.side, line: place.startLine ?? place.line)
        let line = try #require(rows.spot(of: first))
        let last = try #require(
            rows.spot(of: LinePlace(path: place.path, side: place.side, line: place.line)))
        let spot = try #require(
            rows.files.indices.lazy.flatMap { file in
                rows.files[file].rows.indices.lazy.map { CodeRows.Spot(file: file, row: $0) }
            }.first {
                rows[$0].kind == .card
                    && rows.files[$0.file].cards[Int(rows[$0].number)].id == card
            })
        func seen(_ spot: CodeRows.Spot) -> Range<Double> {
            (rows.top(spot) - code.top)..<(rows.bottom(spot) - code.top)
        }
        // What's drawn there is really the card, and as high as its row.
        let drawn = code.code.subviews.contains {
            $0 is HostedRow && !$0.isHidden && abs(Double($0.frame.minY) - rows.top(spot)) < 0.5
                && abs(Double($0.frame.height) - (rows.bottom(spot) - rows.top(spot))) < 0.5
        }
        #expect(drawn, "the card isn't drawn")
        return Landing(
            lines: seen(line).lowerBound..<seen(last).upperBound, row: rows.geometry.look.row,
            card: seen(spot),
            clear: (code.clear.lowerBound - code.top)..<(code.clear.upperBound - code.top))
    }

    // Watches the window for a while on the real clock, as something may still move it a moment
    // later, and nothing can say that no timer or animation is left to do that. The cases have a
    // window each and wait side by side, so all that watching doesn't add up.
    private func rest(_ review: ReviewWindow) async throws {
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(10))
            review.window.layoutIfNeeded()
        }
    }

    private enum Goal { case conversation, finding, draft }

    private struct Case: CustomTestStringConvertible {
        var name: String
        var goal = Goal.conversation
        var start: Int?
        var line = 90
        var lines = 200
        var body = LandingTests.short
        var height = 800.0
        var isResolved = false
        var isViewed = false
        var hasSession = false
        // Files was open at this line before.
        var before: Int?
        // You go there from its row in Feedback, which has read the file already.
        var isInFeedback = false
        var isSideBySide = false
        var testDescription: String { name }
    }

    private func give(_ one: Case, _ place: FindingPlace, _ workspace: Workspace) throws -> (
        ReviewGoal, String
    ) {
        let commit = try #require(CommitID(String(repeating: "a", count: 40)))
        let base = try #require(CommitID(String(repeating: "b", count: 40)))
        switch one.goal {
        case .conversation:
            return (.conversation(try #require(NodeID("T1"))), "conversation:T1")
        case .finding:
            let finding = Finding(kind: .bug, place: place, body: one.body, onDiff: true)
            var run = ReviewRun(
                ReviewOutcome(
                    recommendation: .requestChanges, reason: "", note: "", summary: "",
                    findings: [finding]),
                id: "run", commit: commit, at: Workspace.now, diff: "",
                base: ReviewedBase(branch: "main", mergeBases: [base]))
            run.findings = [SavedFinding(id: "F1", finding, lines: "let line")]
            workspace.review.keep(run)
            workspace.source.agent = AgentFacts()
            return (.finding("F1"), "finding:F1")
        case .draft:
            let note = DraftNote(
                anchor: Anchor(commit: commit, base: base, place: place, text: "let line"),
                text: one.body, finished: true)
            workspace.review.draft.comments = [note]
            return (.draft(note.id), "note:\(note.id.uuidString)")
        }
    }

    @Test(arguments: [
        Case(name: "never opened"),
        Case(name: "never opened, long", body: long),
        Case(name: "never opened, low window", height: 560),
        Case(name: "loaded", before: 10),
        Case(name: "already there to see", before: 85),
        Case(name: "at the foot of the view", before: 71),
        Case(name: "at the foot, medium", body: medium, before: 71),
        Case(name: "at the foot, long", body: long, before: 71),
        Case(name: "with the session", hasSession: true),
        Case(name: "with the session, medium", body: medium, hasSession: true),
        Case(name: "with the session, at the foot", hasSession: true, before: 84),
        Case(name: "with the session, long", body: long, hasSession: true),
        Case(name: "a long file", line: 3900, lines: 4000),
        Case(name: "folded", body: medium, isViewed: true),
        Case(name: "resolved", isResolved: true),
        Case(name: "last line", line: 200, body: medium),
        Case(name: "side by side", body: medium, isSideBySide: true),
        Case(name: "finding", goal: .finding, start: 84, body: medium),
        Case(name: "finding, never opened, with the session", goal: .finding, body: medium,
            hasSession: true),
        Case(name: "finding over many lines", goal: .finding, start: 70, body: medium),
        Case(name: "finding over more lines than fit", goal: .finding, start: 20, body: medium),
        Case(name: "finding at the foot", goal: .finding, start: 88, body: medium, before: 71),
        Case(name: "finding, from Feedback", goal: .finding, body: medium, isInFeedback: true),
        Case(name: "finding, from Feedback, with the session", goal: .finding, body: medium,
            hasSession: true, isInFeedback: true),
        Case(name: "draft", goal: .draft, start: 88, body: medium, before: 71),
    ])
    private func itLandsOnIt(_ one: Case) async throws {
        let place = FindingPlace(
            path: Self.path(6), line: one.line, side: .right, startLine: one.start)
        let threads =
            one.goal == .conversation
            ? [try Self.thread("T1", 6, line: one.line, one.body, isResolved: one.isResolved)] : []
        let workspace = try workspace(threads, lines: one.lines)
        let page = workspace.page
        let (goal, card) = try give(one, place, workspace)
        let seat = one.hasSession ? try FakeSeat(workspace) : nil
        for file in 0..<6 { gate.held.insert(Self.path(file)) }
        if one.isViewed {
            workspace.review.viewed[Self.path(6)] = ViewedMark(
                old: nil, new: String(repeating: "a", count: 40))
        }
        let review = workspace.window()
        defer { review.window.close() }
        review.window.setContentSize(NSSize(width: 1280, height: one.height))
        page.open(try Workspace.key(1))
        page.files.choices.sideBySide = one.isSideBySide
        await page.facts.talkRead?.value
        await workspace.stay()
        await review.settle { page.files.changes == .shown }
        if seat != nil { page.openSession() }
        if let before = one.before {
            gate.held = []
            page.section = .files
            await review.settle { review.code?.hasLines == true }
            page.files.go(
                to: FindingPlace(path: Self.path(6), line: before, side: .right),
                takesFocus: true)
            try await rest(review)
            page.section = .overview
            try await rest(review)
        }
        if one.isInFeedback {
            gate.held = []
            page.section = .feedback
            await review.settle { page.files.wholeDiff(Self.path(6)) != nil }
            try await rest(review)
        }
        page.follow(goal)
        try await rest(review)
        let section = page.section
        expectEqual(section, .files)
        func check(_ when: String) throws {
            let now = try landing(card, place, in: review)
            #expect(now.isRight, "\(when): \(now)")
            // Nothing is in front of it.
            let hasMenu = review.code?.selectionMenu.isHidden == false
            #expect(!hasMenu)
        }
        try check("at once")
        gate.held = []
        try await rest(review)
        try check("once the files above are there")
    }

    private func texts(in view: NSView) -> [NSTextView] {
        ((view as? NSTextView).map { [$0] } ?? []) + view.subviews.flatMap(texts)
    }

    // In Feedback it's found by its words.
    private func words(_ text: String, in review: ReviewWindow) throws -> (Range<Double>, Double) {
        let view = try #require(
            texts(in: review.window.contentView!).first {
                !$0.isHiddenOrHasHiddenAncestor && $0.string.contains(text)
            })
        // The text has one of its own, and the page's is the one round all of them.
        var scroll = try #require(view.enclosingScrollView)
        while let outer = scroll.superview?.enclosingScrollView { scroll = outer }
        let clip = scroll.contentView
        let frame = view.convert(view.bounds, to: clip)
        let top = clip.isFlipped ? frame.minY - clip.bounds.minY : clip.bounds.maxY - frame.maxY
        return (Double(top)..<Double(top + frame.height), Double(clip.bounds.height))
    }

    // In your own pull request each open conversation waits for you, so they all start open and
    // what you go to has a page under it.
    private static var yours: PRQueue {
        get throws {
            PRQueue(
                try [1, 2].map { number in
                    var row = try Workspace.row(number)
                    row.isYours = true
                    return row
                })
        }
    }

    @Test(arguments: [false, true], [900.0, 1280])
    func feedbackLandsOnTheConversation(_ isLong: Bool, _ width: Double) async throws {
        let threads = try (0..<9).map { at in
            try Self.thread(
                "T\(at)", at, line: nil,
                "Number \(at). " + (isLong && at == 5 ? Self.long : Self.short),
                isResolved: at == 2)
        }
        let workspace = try workspace(threads)
        workspace.source.list.queue = try Self.yours
        let page = workspace.page
        let review = workspace.window()
        defer { review.window.close() }
        review.window.setContentSize(NSSize(width: width, height: 700))
        page.open(try Workspace.key(1))
        await page.facts.talkRead?.value
        try await rest(review)
        await workspace.stay()
        await review.settle { page.files.changes == .shown }
        page.showInFeedback(.conversation(try #require(NodeID("T5"))))
        try await rest(review)
        let (at, height) = try words("Number 5.", in: review)
        // Its head and its code are above the words.
        #expect(at.lowerBound > 85 && at.lowerBound < 140)
        #expect(isLong || at.upperBound < height)
        for _ in 0..<3 { page.stepTalk(1) }
        try await rest(review)
        let current = try #require(page.talkFolds.current?.text)
        let step = try words("Number \(current.dropFirst()).", in: review)
        #expect(step.0.lowerBound > 85 && step.0.upperBound < step.1)
        // One that's resolved is the last on the page, and only there once you go to it.
        page.showInFeedback(.conversation(try #require(NodeID("T2"))))
        try await rest(review)
        let last = try words("Number 2.", in: review)
        #expect(last.0.lowerBound > 85 && last.0.upperBound < last.1)
    }

    // M, in the code and then in Feedback.
    @Test(arguments: [900.0, 1280]) func theNextOneIsInSight(_ width: Double) async throws {
        let workspace = try workspace([
            try Self.thread("T1", 6, line: 90, "Number 1. " + Self.medium),
            try Self.thread("T2", 3, line: nil, "Number 2. " + Self.short),
        ])
        let page = workspace.page
        let review = workspace.window()
        defer { review.window.close() }
        review.window.setContentSize(NSSize(width: width, height: 700))
        page.open(try Workspace.key(1))
        await page.facts.talkRead?.value
        await workspace.stay()
        await review.settle { page.walk.stops.first?.line != nil }
        try review.press("m")
        try await rest(review)
        let place = FindingPlace(path: Self.path(6), line: 90, side: .right)
        let there = try landing("conversation:T1", place, in: review)
        #expect(there.isRight, "\(there)")
        try review.press("m")
        try await rest(review)
        let (at, height) = try words("Number 2.", in: review)
        #expect(page.section == .feedback && at.lowerBound > 0 && at.upperBound < height)
    }

    // The caret isn't at the first one yet when you're already on to the next.
    @Test func theNextOneTwiceWhileAFileLoads() async throws {
        let workspace = try workspace([
            try Self.thread("T1", 2, line: 90, Self.short),
            try Self.thread("T2", 6, line: 90, Self.short),
        ])
        let page = workspace.page
        for file in 0..<12 { gate.held.insert(Self.path(file)) }
        let review = workspace.window()
        defer { review.window.close() }
        page.open(try Workspace.key(1))
        await page.facts.talkRead?.value
        await workspace.stay()
        await review.settle { page.walk.stops.first?.line != nil }
        try review.press("m")
        try await rest(review)
        try review.press("m")
        expectEqual(page.lastStop?.stop.card.text, "conversation:T2")
        gate.held = []
        try await rest(review)
        let place = FindingPlace(path: Self.path(6), line: 90, side: .right)
        let there = try landing("conversation:T2", place, in: review)
        #expect(there.isRight, "\(there)")
    }

    private func drawn(in review: ReviewWindow) -> Int {
        texts(in: review.window.contentView!).count { $0.string.hasPrefix("Number ") }
    }

    // Two pull requests, the first with as many conversations as that, and both read before.
    private func kept(_ count: Int) async throws -> (Workspace, ReviewWindow) {
        let (key, other) = (try Workspace.key(1), try Workspace.key(2))
        let threads = try (0..<count).map {
            try Self.thread("T\($0)", $0, line: nil, "Number \($0). " + Self.short)
        }
        let workspace = try workspace([])
        workspace.source.list.queue = try Self.yours
        workspace.links.talk = { [talk = workspace.talk] pr in
            var talk = talk
            if pr == key { talk.threads = threads }
            return talk
        }
        let page = workspace.page
        let review = workspace.window()
        page.open(key)
        await review.settle { drawn(in: review) == count }
        page.open(other)
        await page.facts.talkRead?.value
        await review.settle { drawn(in: review) == 0 }
        return (workspace, review)
    }

    // The top of the page doesn't wait for all the conversations under it.
    @Test func aLongOverviewStartsWithItsTop() async throws {
        let (workspace, review) = try await kept(40)
        defer { review.window.close() }
        workspace.page.open(try Workspace.key(1))
        review.window.layoutIfNeeded()
        let first = drawn(in: review)
        #expect(first > 0 && first <= TalkFolds.step)
        await review.settle { drawn(in: review) == 40 }
    }

    // What leads to one of them goes there, however far down it is.
    @Test(arguments: [false, true])
    func aLongFeedbackGoesToTheLastOne(_ isWithKeys: Bool) async throws {
        let (workspace, review) = try await kept(40)
        defer { review.window.close() }
        let page = workspace.page
        page.open(try Workspace.key(1))
        let id = try #require(page.talkOrder.dropFirst(30).first)
        if isWithKeys {
            review.window.layoutIfNeeded()
            page.section = .feedback
            for _ in 0...30 { page.stepTalk(1) }
            #expect(page.talkFolds.current == id)
        } else {
            page.showInFeedback(.conversation(id))
        }
        try await rest(review)
        let at = try words("Number \(id.text.dropFirst()).", in: review).0
        #expect(at.lowerBound > 85 && at.lowerBound < 140)
    }

    // One about no line is only there, and you see all of its box.
    @Test(arguments: [900.0, 1280]) func feedbackLandsOnTheFinding(_ width: Double) async throws {
        let workspace = try workspace(
            try (0..<9).map { try Self.thread("T\($0)", $0, line: nil, Self.long) })
        let (key, commit) = (try Workspace.key(1), String(repeating: "a", count: 40))
        workspace.review.keep(
            ReviewRun(
                ReviewOutcome(
                    recommendation: .requestChanges, reason: "", note: "", summary: "",
                    findings: (0..<9).map {
                        Finding(
                            kind: .bug, place: nil, body: "Title \($0)\n\nFinding \($0). Words.",
                            onDiff: false)
                    }),
                id: "run", commit: try #require(CommitID(commit)), at: Workspace.now, diff: ""))
        workspace.source.agent = AgentFacts()
        for id in ["a", "b", "c", "d"] {
            workspace.source.rules.add(
                ReviewRule(id: id, text: "Late.", finding: "old", title: "Late", number: 7),
                to: key.repo)
        }
        let page = workspace.page
        let review = workspace.window()
        defer { review.window.close() }
        review.window.setContentSize(NSSize(width: width, height: 700))
        page.open(key)
        await page.facts.talkRead?.value
        try await rest(review)
        await workspace.stay()
        await review.settle { page.files.changes == .shown }
        let id = try #require(page.findings.open.dropFirst(5).first?.id)
        page.showInFeedback(.finding(id))
        try await rest(review)
        // Its title and what it's about are above the words, and its buttons under them.
        let (at, height) = try words("Finding 5.", in: review)
        #expect(at.lowerBound > 60 && at.lowerBound < 125, "\(at)")
        #expect(at.upperBound + 50 < height)
        // The rules are under all of them, out of sight.
        page.showInFeedback(.findings)
        try await rest(review)
        let before = try words("Finding 5.", in: review).0
        page.showInFeedback(.rules)
        try await rest(review)
        let after = try words("Finding 5.", in: review).0
        #expect(after.lowerBound < before.lowerBound - 40, "\(before) \(after)")
    }
    // Your own is folded until something leads to it.
    @Test func feedbackLandsOnYourDraftAndYourNotes() async throws {
        let workspace = try workspace(
            try (0..<9).map { try Self.thread("T\($0)", $0, line: nil, Self.long) })
        let commit = try #require(CommitID(String(repeating: "a", count: 40)))
        let base = try #require(CommitID(String(repeating: "b", count: 40)))
        let notes = (0..<9).map { at in
            let place = FindingPlace(path: Self.path(at), line: 4, side: .right)
            return DraftNote(
                anchor: Anchor(commit: commit, base: base, place: place, text: "let line"),
                text: "Comment \(at). Words.", finished: true)
        }
        workspace.review.draft.comments = notes
        let page = workspace.page
        let review = workspace.window()
        defer { review.window.close() }
        review.window.setContentSize(NSSize(width: 1280, height: 700))
        page.open(try Workspace.key(1))
        await page.facts.talkRead?.value
        try await rest(review)
        page.showInFeedback(.draft(notes[5].id))
        try await rest(review)
        let (at, height) = try words("Comment 5.", in: review)
        #expect(at.lowerBound > 60 && at.lowerBound < 125, "\(at)")
        #expect(at.upperBound + 50 < height)
        // Add note goes to the one it opens, under all the conversations, with its buttons.
        page.notes.writeOnAll(in: .feedback)
        page.notes.type(try #require(page.notes.all.first?.id), "Ask about it.")
        page.go(.notes)
        try await rest(review)
        let (note, end) = try words("Ask about it.", in: review)
        #expect(note.lowerBound > 60 && note.upperBound + 30 < end, "\(note)")
    }
}
