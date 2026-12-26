// Explain in the review window (docs/behaviour/review-window.md, "Explain"): where its card stands,
// what brings it and what ends it. The card's own states are in ExplainModelTests.
import AppKit
import BifrostFoundation
import BifrostTestSupport
import BifrostWindows
import Foundation
import Testing

@testable import BifrostKeyboard
@testable import BifrostLook
@testable import BifrostReviews
@testable import BifrostReviewsUI

@MainActor
@Suite("Explain in the review window", .testTimeLimit)
struct ExplainCardTests {
    private let workspace: Workspace
    private let folder: TemporaryFolder
    private let path = "Sources/File0.swift"
    private var page: ReviewPage { workspace.page }
    private var files: FilesPage { page.files }

    init() throws {
        workspace = try Workspace()
        folder = try TemporaryFolder()
    }

    // An agent that's asked at once, or no agent.
    @discardableResult
    private func offer(
        _ cli: MadeUpCLI?, isOn: Bool = true, asks: Bool = false
    ) throws -> ExplainModel {
        var choices = ExplainChoices()
        if !asks { choices.always = [try Workspace.key(1).repo] }
        let folder = folder.url.appending(path: "explain")
        let model = ExplainModel(
            store: ExplainStore(choices, keep: { _ in }), isOn: isOn,
            run: {
                cli.map {
                    ExplainRun(
                        claude: ClaudeRunner(path: "/fake", baseEnvironment: [:], runner: $0),
                        folder: folder, log: .none)
                }
            }, model: { .standard })
        workspace.links.explain = model
        return model
    }

    // The first pull request on its files, with the lines of the first of them.
    private func load() async throws {
        page.open(try Workspace.key(1))
        page.section = .files
        await files.loading?.value
        files.heard(.needs(path: path))
        await files.diffs[path]?.value
    }

    private func select(_ lines: ClosedRange<Int>, _ side: DiffSide = .right) {
        let place = FindingPlace(
            path: path, line: lines.upperBound, side: side, startLine: lines.lowerBound)
        files.heard(
            .moved(
                caret: LinePlace(path: path, side: side, line: lines.upperBound),
                selection: [place]))
    }

    private func again(
        head: Character = "a", target: String? = nil, tip: Character? = nil,
        _ scope: ReviewScope = .all
    ) throws {
        let old = try Workspace.facts(try Workspace.key(1))
        let head = try #require(CommitID(String(repeating: head, count: 40)))
        let tip = try tip.map { try #require(CommitID(String(repeating: $0, count: 40))) }
        files.show(
            Workspace.comparison(
                PRNow(
                    key: old.key, head: head, target: target ?? old.target, tip: tip ?? old.tip),
                scope, files: 3))
    }

    @Test func theCardIsUnderTheLastLineAndTheMenuMakesRoom() async throws {
        defer { folder.remove() }
        let model = try offer(MadeUpCLI())
        try await load()
        // With the caret nowhere there's nothing to explain.
        page.explainLines()
        #expect(model.card == nil && page.explainCards.isEmpty)
        select(3...5)
        #expect(page.canExplain && !page.writing.hidesMenu)
        page.explainLines()
        await ended(model.running)
        let card = try #require(model.card)
        #expect(card.state == .answer("It adds.") && card.request?.lineCount == 3)
        expectEqual(
            page.explainCards,
            [
                CardPlace(
                    id: WritingCardID.explain(card.id).text, path: path,
                    under: LinePlace(path: path, side: .right, line: 5))
            ])
        #expect(page.writing.hidesMenu && workspace.review.draft == ReviewDraft())
        // Its lines are marked, also when you go on to other ones.
        #expect(page.explainedPlace == card.place && card.place.startLine == 3)
        select(7...8)
        expectEqual(page.explainedPlace, card.place)
        #expect(!page.writing.hidesMenu)
        select(3...5)
        #expect(page.writing.hidesMenu)
        page.closeExplain()
        #expect(!page.writing.hidesMenu && page.explainCards.isEmpty)
        #expect(page.explainedPlace == nil)
    }

    // New lines keep their numbers in every comparison of the same head. Everything else is under
    // the header, as the line with that number can be another one.
    @Test func anotherComparisonNeverPutsItUnderAnotherLine() async throws {
        defer { folder.remove() }
        let model = try offer(MadeUpCLI())
        try await load()
        select(3...5)
        page.explainLines()
        await ended(model.running)
        try again(.sinceReview)
        expectEqual(page.explainCards.first?.under?.line, 5)
        try again(head: "c")
        #expect(page.explainCards.count == 1 && page.explainCards.first?.under == nil)
        #expect(page.explainedPlace == nil)
    }

    // With another target the old lines can be others, though the head is the same.
    @Test func anotherTargetTakesAnOldLineAway() async throws {
        defer { folder.remove() }
        let model = try offer(MadeUpCLI())
        let lines = (1...20).map { "let line\($0) = \($0)" }
        let diff = try #require(FileDiff(old: lines, new: lines, changes: []))
        workspace.links.diff = { _, _, _ in diff }
        for (side, stays) in [(DiffSide.left, false), (.right, true)] {
            try await load()
            select(3...5, side)
            page.explainLines()
            await ended(model.running)
            expectEqual(page.explainCards.first?.under?.line, 5)
            try again(target: "next", tip: "d")
            expectEqual((page.explainCards.first?.under != nil), stays)
            expectEqual(page.explainCards.count, 1)
            page.open(try Workspace.key(2))
        }
    }

    // Yours, the agent's finding and Explain's card all come from somewhere else, and none of them
    // may be forgotten where the code is drawn.
    @Test func everyKindOfCardShowsUnderOneLine() async throws {
        defer { folder.remove() }
        let model = try offer(MadeUpCLI())
        let facts = try Workspace.facts(try Workspace.key(1))
        let place = FindingPlace(path: path, line: 3, side: .right)
        let finding = Finding(kind: .bug, place: place, body: "Off by one.", onDiff: true)
        var run = ReviewRun(
            ReviewOutcome(
                recommendation: .comment, reason: "", note: "", summary: "", findings: [finding]),
            id: "run", commit: facts.head, at: Workspace.now, diff: "",
            base: ReviewedBase(branch: "main", mergeBases: [facts.tip]))
        run.findings = [SavedFinding(id: "run-0", finding, lines: "let line3 = 3")]
        workspace.review.keep(run)
        workspace.source.agent = AgentFacts()
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        page.writing.comment(on: place)
        let note = try #require(workspace.review.draft.comments.last?.id)
        select(3...3)
        page.explainLines()
        await ended(model.running)
        let card = try #require(model.card)
        let ids: [WritingCardID] = [.note(note), .finding("run-0"), .explain(card.id)]
        let line = LinePlace(path: path, side: .right, line: 3)
        await review.settle {
            let shown = review.code?.rows.files.first?.cards.filter { $0.under == line }
            return shown?.map(\.id) == ids.map(\.text)
        }
    }

    @Test func leavingThePullRequestOrTheWindowEndsTheRun() async throws {
        defer { folder.remove() }
        let cli = MadeUpCLI(waits: true)
        let model = try offer(cli)
        let leave: [() throws -> Void] = [
            { page.open(try Workspace.key(2)) }, { page.stop() },
        ]
        for (index, leave) in leave.enumerated() {
            try await load()
            select(3...5)
            page.explainLines()
            try #require(await waitUntil { cli.runs.values.count == index + 1 })
            expectEqual(model.card?.state, .explaining)
            try leave()
            #expect(model.card == nil && page.explainCards.isEmpty)
            await ended(model.running)
        }
    }

    @Test func theKeyAndTheMenuExplainWhatIsSelected() async throws {
        defer { folder.remove() }
        let model = try offer(MadeUpCLI())
        let review = workspace.window()
        defer { review.window.close() }
        #expect(!review.menuState.can(.explain))
        await review.openFiles(try Workspace.key(1))
        await review.settle { files.reading.currentLine?.line == 1 }
        #expect(review.menuState.can(.explain))
        try review.press("e")
        expectEqual(model.card?.place.line, 1)
        await ended(model.running)
        // It's really drawn, and it takes neither the focus nor your place.
        let card = try #require(page.explainCards.first)
        await review.settle { review.code?.rows.cardHeights[card.id] != nil }
        #expect(review.window.firstResponder === review.code?.code)
        page.closeExplain()
        await review.settle { review.code?.rows.cardHeights.isEmpty == true }
        review.run(.explain)
        expectEqual(model.card?.state, .explaining)
        await ended(model.running)
    }

    // The menu under the selection, in the window: what's in it, what it's about, and Escape.
    @Test func theMenuOfTheSelectionExplainsIt() async throws {
        defer { folder.remove() }
        let model = try offer(MadeUpCLI())
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        await review.settle { files.reading.currentLine?.line == 1 }
        let code = try #require(review.code)
        expectEqual(code.actions.all.map(\.name), ["Comment", "Private note", "Explain"])
        // As the mouse leaves it.
        func select(_ line: Int) async throws {
            let place = CodePlace(path: path, side: .right, line: line, at: 0)
            let from = try #require(code.codeLines.rect(place))
            for (type, x) in [
                (NSEvent.EventType.leftMouseDown, 1.0), (.leftMouseDragged, 30), (.leftMouseUp, 30),
            ] {
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: type,
                        location: code.code.convert(
                            NSPoint(x: from.minX + x, y: from.midY), to: nil),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: review.window.windowNumber, context: nil, eventNumber: 0,
                        clickCount: 1, pressure: 1))
                switch type {
                case .leftMouseDown: code.code.mouseDown(with: event)
                case .leftMouseDragged: code.code.mouseDragged(with: event)
                default: code.code.mouseUp(with: event)
                }
            }
            await review.settle { !code.selectionMenu.isHidden }
        }
        try await select(2)
        try review.press("Escape")
        #expect(code.selectionMenu.isHidden && !code.selection.isEmpty)
        try await select(3)
        code.choose(try #require(code.actions.all.last))
        #expect(model.card?.place.line == 3 && code.selectionMenu.isHidden)
        await ended(model.running)
        // With the menu closed Escape is the card's again, and that doesn't open the menu.
        try review.press("Escape")
        #expect(model.card == nil)
        await review.settle { code.rows.cardHeights.isEmpty }
        #expect(!page.writing.hidesMenu && code.selectionMenu.isHidden)
    }

    // What you select in the code itself, unified and side by side, is what's sent. A part of a
    // line is the whole line, and lines that are folded away between two others go along with them.
    @Test(arguments: [false, true])
    func theLinesYouSelectAreTheLinesThatGo(isSideBySide: Bool) async throws {
        defer { folder.remove() }
        let model = try offer(MadeUpCLI(), asks: true)
        let old = (1...60).map { "old \($0)" }
        var new = (1...60).map { "old \($0)" }
        new.replaceSubrange(1...1, with: ["new 2", "new 2b"])
        new[50] = "new 51"
        let diff = try #require(
            FileDiff(
                old: old, new: new,
                changes: [
                    LineChange(old: 2..<3, new: 2..<4), LineChange(old: 50..<51, new: 51..<52),
                ]))
        workspace.links.diff = { _, _, _ in diff }
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        if isSideBySide { review.run(.sideBySide) }
        await review.settle { review.code?.rows.geometry.isSideBySide == isSideBySide }
        let code = try #require(review.code)
        func place(_ line: Int, _ at: Int, _ side: DiffSide, _ path: String? = nil) -> CodePlace {
            CodePlace(path: path ?? self.path, side: side, line: line, at: at)
        }
        func select(_ from: CodePlace, _ to: CodePlace) {
            code.selection.put(.init(from, to))
            code.sayMoved()
        }
        let cases: [(CodePlace, CodePlace, [String])] = [
            (place(2, 0, .left), place(2, 5, .left), ["old 2"]),
            (place(2, 2, .right), place(3, 3, .right), ["new 2", "new 2b"]),
            (place(3, 1, .right), place(3, 2, .right), ["new 2b"]),
            (place(5, 0, .right), place(49, 1, .right), Array(new[4...48])),
        ]
        for (from, to, lines) in cases {
            select(from, to)
            await review.settle {
                guard let at = files.reading.currentLine else { return false }
                return (at.startLine ?? at.line, at.line, at.side) == (from.line, to.line, to.side)
            }
            page.explainLines()
            let request = try #require(model.card?.request)
            let end = "<code>\n" + lines.joined(separator: "\n") + "\n</code>"
            #expect(request.text.hasSuffix(end) && request.lineCount == lines.count)
            // It brings its lines up first, and that would take the next selection away.
            await review.settle { files.reading.currentLine != nil }
            page.closeExplain()
        }
        // In two files there's no saying which, so the key only takes you back to the caret.
        let second = "Sources/File1.swift"
        await review.settle { files.file(second)?.diff != nil }
        select(place(53, 0, .right), place(2, 1, .right, second))
        await review.settle { files.reading.wayBack?.path == second }
        page.explainLines()
        #expect(model.card == nil)
    }

    // What the card shows is what the agent gets, to the byte, also when somebody pushes while it
    // asks, and only the lines of then.
    @Test func whatIsShownIsWhatIsSent() async throws {
        defer { folder.remove() }
        let cli = MadeUpCLI()
        let model = try offer(cli, asks: true)
        let review = workspace.window()
        defer { review.window.close() }
        let token = "ghp_" + String(repeating: "A", count: 36)
        let odd = ["a\rb", "👩‍👩‍👧 e\u{301}", "\u{1B}[31m\u{7}\u{200B}"]
        try await show(odd + ["let key = \"\(token)\""], in: review)
        let request = try #require(model.card?.request)
        #expect(request.text.hasSuffix("let key = \"***\"\n</code>"))
        let shown = try await area(review, request.text)
        expectEqual(Array(shown.text.string.utf8), Array(request.text.utf8))
        try again(head: "c")
        #expect(model.card?.request == request && page.explainCards.first?.under == nil)
        let saved = workspace.review
        model.send()
        await ended(model.running)
        expectEqual(cli.runs.values.map { Array($0.utf8) }, [Array(request.text.utf8)])
        #expect(workspace.review == saved && workspace.commands.isEmpty)
    }

    // In a text box E is a letter and Cmd+Return is the box's own.
    @Test func inATextBoxTheKeysAreTheBoxs() async throws {
        defer { folder.remove() }
        let cli = MadeUpCLI()
        let model = try offer(cli, asks: true)
        let review = workspace.window()
        review.hasKeys = { true }
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        await review.settle { files.reading.currentLine?.line == 1 }
        try review.press("e")
        let card = try #require(model.card)
        let id = WritingCardID.explain(card.id).text
        await review.settle { review.code?.showsStart(ofCard: id) == true }
        select(3...3)
        try review.press("c")
        await review.settle { review.window.firstResponder is WritingTextView }
        await review.settle { page.writing.focus == nil }
        try review.press("e")
        let box = try #require(review.window.firstResponder as? NSTextView)
        #expect(box.string == "e" && model.card?.id == card.id)
        let enter = try #require(
            USKeyboard.keyEvent(
                down: true, id: "Enter", mods: [.meta], isRepeat: false, window: review.window))
        _ = review.window.performKeyEquivalent(with: enter)
        #expect(model.card?.state == .asking && cli.starts.values.isEmpty)
    }

    // The question is answered with Cmd+Return and never with E, and Esc closes the card and ends
    // its run.
    @Test func theCardWithoutTheMouse() async throws {
        defer { folder.remove() }
        let cli = MadeUpCLI(waits: true)
        let model = try offer(cli, asks: true)
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        await review.settle { files.reading.currentLine?.line == 1 }
        let enter = try #require(
            USKeyboard.keyEvent(
                down: true, id: "Enter", mods: [.meta], isRepeat: false, window: review.window))
        #expect(!review.window.performKeyEquivalent(with: enter))
        try review.press("e")
        let first = try #require(model.card)
        try review.press("e")
        try review.press("e", isRepeat: true)
        #expect(model.card?.id == first.id && model.card?.state == .asking)
        #expect(cli.runs.values.isEmpty)
        // It isn't the card's while the focus is in a list.
        let code = try #require(review.window.firstResponder)
        #expect(review.window.makeFirstResponder(review.listTable.table))
        try review.press("Escape")
        #expect(model.card != nil)
        #expect(review.window.makeFirstResponder(code))
        let id = WritingCardID.explain(first.id).text
        await review.settle { review.code?.showsStart(ofCard: id) == true }
        // Only the window with the keys sends anything.
        #expect(!review.window.performKeyEquivalent(with: enter))
        expectEqual(model.card?.state, .asking)
        review.hasKeys = { true }
        #expect(review.window.performKeyEquivalent(with: enter))
        expectEqual(model.card?.state, .explaining)
        try #require(await waitUntil { cli.runs.values.count == 1 })
        try review.press("Escape")
        #expect(model.card == nil)
        await ended(model.running)
        // Nothing was ticked, so it asks again.
        try review.press("e")
        expectEqual(model.card?.state, .asking)
        try review.press("Escape")
        #expect(model.card == nil && cli.runs.values.count == 1)
    }

    // You ask, scroll on, and press Cmd+Return for something else.
    @Test func whatIsOutOfSightIsNotSent() async throws {
        defer { folder.remove() }
        let cli = MadeUpCLI(waits: true)
        let model = try offer(cli, asks: true)
        let review = workspace.window()
        review.hasKeys = { true }
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        await review.settle { files.reading.currentLine?.line == 1 }
        let enter = try #require(
            USKeyboard.keyEvent(
                down: true, id: "Enter", mods: [.meta], isRepeat: false, window: review.window))
        select(60...60)
        try review.press("e")
        let id = WritingCardID.explain(try #require(model.card).id).text
        let code = try #require(review.code)
        await review.settle { code.showsStart(ofCard: id) }
        // Past it, and then with only its first few points at the bottom.
        let top = try #require(cardTop(code, id))
        for y in [top + 400, top - Double(code.contentView.bounds.height) + 5] {
            code.go(to: y)
            #expect(!code.showsStart(ofCard: id))
            #expect(review.window.performKeyEquivalent(with: enter))
            #expect(model.card?.state == .asking && cli.runs.values.isEmpty)
            #expect(code.showsStart(ofCard: id))
        }
        // Folded away it isn't there to see either.
        files.fold(path)
        await review.settle { cardTop(code, id) == nil }
        #expect(review.window.performKeyEquivalent(with: enter))
        #expect(model.card?.state == .asking && files.file(path)?.folded == false)
        await review.settle { cardTop(code, id) != nil }
        // Back in sight, the next one sends.
        code.bringUp(card: id)
        #expect(review.window.performKeyEquivalent(with: enter))
        expectEqual(model.card?.state, .explaining)
        page.closeExplain()
        await ended(model.running)
    }

    private func cardTop(_ code: CodeView, _ id: String) -> Double? {
        for (at, file) in code.rows.files.enumerated() {
            for (row, one) in file.rows.enumerated() where one.kind == .card {
                if file.cards[Int(one.number)].id == id {
                    return code.rows.top(CodeRows.Spot(file: at, row: row))
                }
            }
        }
        return nil
    }

    // MARK: - A long text

    // A selection as long as Explain takes, by its lines and by its size.
    private enum Long: CaseIterable {
        case lines, bytes

        var code: [String] {
            switch self {
            case .lines: (1...ExplainRequest.maxLines).map { "let line\($0) = \($0)" }
            case .bytes:
                (1...247).map {
                    "let line\($0) = \"\(String(repeating: "word ", count: 21))\" // end \($0)"
                }
            }
        }

        // The end of the text that's sent.
        var end: String { "\(code.last ?? "")\n</code>" }
    }

    // Opens the card on all of the first file.
    private func show(_ code: [String], in review: ReviewWindow) async throws {
        let diff = try #require(
            FileDiff(
                old: [], new: code, changes: [LineChange(old: 1..<1, new: 1..<(code.count + 1))]))
        workspace.links.diff = { _, _, _ in diff }
        await review.openFiles(try Workspace.key(1))
        select(1...code.count)
        page.explainLines()
    }

    // The text of the card, once it has its size.
    private func area(_ review: ReviewWindow, _ text: String) async throws -> ProseArea {
        func find(_ view: NSView?) -> ProseArea? {
            guard let view else { return nil }
            if let area = view as? ProseArea, area.text.string == text { return area }
            return view.subviews.lazy.compactMap { find($0) }.first
        }
        await review.settle { (find(review.code)?.frame.height ?? 0) > 0 }
        return try #require(find(review.code))
    }

    // What you say yes to can be read to its last line, and never takes more than a part of the
    // window.
    @Test(arguments: Long.allCases)
    private func aLongTextScrollsInTheCard(_ long: Long) async throws {
        defer { folder.remove() }
        let answer = (1...200).map { "Sentence \($0) of a long answer." }.joined(separator: "\n")
        let model = try offer(MadeUpCLI(answer: answer), asks: true)
        let review = workspace.window()
        defer { review.window.close() }
        try await show(long.code, in: review)
        let request = try #require(model.card?.request)
        #expect(request.lineCount == long.code.count && request.text.hasSuffix(long.end))
        try check(try await area(review, request.text))
        model.send()
        await ended(model.running)
        try check(try await area(review, answer))
        model.showText(true)
        try check(try await area(review, request.text))
    }

    private func check(_ area: ProseArea) throws {
        #expect(abs(area.frame.height - WritingLook.mostText) < 0.5)
        expectEqual(area.verticalScroller?.isHidden, false)
        let (layout, container) = (
            try #require(area.text.layoutManager), try #require(area.text.textContainer)
        )
        layout.ensureLayout(for: container)
        expectEqual(layout.glyphRange(for: container).upperBound, layout.numberOfGlyphs)
        #expect(area.text.frame.height >= layout.usedRect(for: container).maxY)
        area.text.scrollToEndOfDocument(nil)
        #expect(area.contentView.bounds.maxY >= layout.usedRect(for: container).maxY)
    }

    // The same for a person to look at, in .build/pictures (ReviewWindowTests has the others).
    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"),
        arguments: Long.allCases)
    private func pictures(_ long: Long) async throws {
        defer { folder.remove() }
        let answer = (1...60).map {
            "Part \($0) reads the value, checks that it isn't empty and gives it back, or throws "
                + "an error that says which one was missing."
        }.joined(separator: "\n")
        for part in ["question", "shared", "answer"] {
            for end in ["top", "end"] {
                let model = try offer(MadeUpCLI(answer: answer), asks: true)
                let review = workspace.window()
                defer { review.window.close() }
                try await show(long.code, in: review)
                var text = try #require(model.card?.request?.text)
                if part != "question" {
                    model.send()
                    await ended(model.running)
                    if part == "answer" { text = answer } else { model.showText(true) }
                }
                let area = try await area(review, text)
                if end == "end" { area.text.scrollToEndOfDocument(nil) }
                area.scrollToVisible(area.bounds)
                review.window.layoutIfNeeded()
                let image = try #require(
                    Snapshot.image(of: review.split.view, background: .windowBackgroundColor))
                let folder = try Repo.root().appending(path: ".build/pictures")
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: true)
                try Snapshot.png(image)?.write(
                    to: folder.appending(path: "explain-\(part)-\(long)-\(end).png"))
            }
        }
    }

    @Test(arguments: [true, false])
    func withNoAgentOrSwitchedOffThereIsNothing(isOn: Bool) async throws {
        defer { folder.remove() }
        let model = try offer(isOn ? nil : MadeUpCLI(), isOn: isOn)
        let review = workspace.window()
        defer { review.window.close() }
        await review.openFiles(try Workspace.key(1))
        await review.settle { files.reading.currentLine?.line == 1 }
        #expect(!page.canExplain && !review.menuState.can(.explain))
        expectEqual(page.codeActions.all.map(\.name), ["Comment", "Private note"])
        try review.press("e")
        review.run(.explain)
        #expect(model.card == nil && page.explainCards.isEmpty)
    }
}
