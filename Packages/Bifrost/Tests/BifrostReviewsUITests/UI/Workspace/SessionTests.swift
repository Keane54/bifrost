// The agent's session in the window (docs/behaviour/review-window.md, "The session"), with a view
// that takes the keys in place of the real chat.
import AppKit
import BifrostFoundation
import BifrostTestSupport
import BifrostWindows
import Foundation
import Testing

@testable import BifrostKeyboard
@testable import BifrostReviews
@testable import BifrostSessions
@testable import BifrostReviewsUI

class FakeChat: NSView, ChatKeyTarget {
    let sessionId: String
    let isComposing = false
    var keys: [String] = []
    var typed: [String] = []
    var focus: [Bool] = []

    init(_ id: SessionID) {
        sessionId = id.text
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) { typed.append(event.characters ?? "") }

    // It keeps the space bar, as while you're dictating.
    func chatKey(_ event: KeyEvent, dictationKey: KeyCode?) -> Bool {
        if event.isDown { keys.append("\(event.keyCode.rawValue)") }
        return event.keyCode == dictationKey
    }

    func chatFocus(_ focused: Bool, dictationKey: KeyCode?) { focus.append(focused) }
}

// With lines as a session has them, for a picture.
final class FakeTerminal: FakeChat {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let text = [
            "> Review the pull request.", "", "I\u{2019}ll read the change and what it touches.",
            "", "  Read src/basket.ts", "  Read src/checkout.ts", "",
            "The collection point is kept when somebody signs out.",
        ].joined(separator: "\n")
        text.draw(
            in: bounds,
            withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor(white: 0.85, alpha: 1),
            ])
    }
}

@MainActor
@Observable
final class FakeSeat {
    var session: PageSession?
    @ObservationIgnored var chats: [SessionID: FakeChat] = [:]
    @ObservationIgnored var log: [String] = []
    @ObservationIgnored var texts: [String] = []
    @ObservationIgnored var refusal: InputRefusal?

    init(_ workspace: Workspace, _ state: SessionState = .idle) throws {
        session = PageSession(id: try Self.id(1), state: state)
        let links = workspace.links
        links.session = { [weak self] _ in self?.session }
        links.openSession = { [weak self] _ in { self?.log.append("main") } }
        links.seat = SessionSeat(
            take: { [weak self] id in
                self?.log.append("take")
                let chat = self?.chats[id] ?? FakeChat(id)
                self?.chats[id] = chat
                return chat
            },
            leave: { [weak self] _ in self?.log.append("leave") },
            focus: { [weak self] in
                guard let chat = self?.chats[$0] else { return }
                chat.window?.makeFirstResponder(chat)
            },
            put: { [weak self] _, text in
                self?.texts.append(text)
                return self?.refusal
            }, dictationKey: { KeyCode(.space) })
    }

    static func id(_ number: Int) throws -> SessionID {
        try #require(SessionID("5a0e0001-0000-4000-8000-00000000000\(number)"))
    }
}

@Suite("the session in the review window", .testTimeLimit)
@MainActor
struct SessionTests {
    private let workspace: Workspace
    private let seat: FakeSeat
    private var page: ReviewPage { workspace.page }

    init() throws {
        workspace = try Workspace()
        seat = try FakeSeat(workspace)
    }

    private func open(_ width: CGFloat = 1280) throws -> ReviewWindow {
        let window = workspace.window()
        window.window.setContentSize(NSSize(width: width, height: 800))
        window.window.layoutIfNeeded()
        page.open(try Workspace.key(1))
        page.openSession()
        window.window.layoutIfNeeded()
        return window
    }

    private func chat() throws -> FakeChat { try #require(seat.chats[try FakeSeat.id(1)]) }

    // Where it is in the window.
    private func rect(_ window: ReviewWindow) -> NSRect {
        let view = window.split.session.pane.view
        let rect = view.convert(view.bounds, to: nil)
        return NSRect(
            x: rect.minX.rounded(), y: rect.minY.rounded(), width: rect.width.rounded(),
            height: rect.height.rounded())
    }

    @Test func itIsUnderTheCodeUntilYouMoveIt() async throws {
        let window = try open()
        defer { window.window.close() }
        let under = rect(window)
        #expect(under.minY == 0 && under.height > 300 && under.height < 400)
        #expect(under.width > 900 && !page.sessionPlace.isBeside)
        #expect(try chat().frame.width > 880 && chat().window === window.window)

        page.moveSession()
        window.window.layoutIfNeeded()
        let beside = rect(window)
        #expect(beside.width == SessionSplit.usualWidth && beside.height > 700)
        #expect(beside.maxX == 1280 && page.sessionPlace.isBeside)
        // Your own place for it, whichever pull request is open.
        expectEqual(workspace.kept.last?.sessionIsBeside, true)
        page.open(try Workspace.key(2))
        await window.settle { window.split.session.pane.session == nil }
        expectEqual(seat.log, ["take", "leave"])
        page.openSession()
        window.window.layoutIfNeeded()
        let next = rect(window)
        expectEqual(next.width, 432)

        page.moveSession()
        window.window.layoutIfNeeded()
        expectEqual(rect(window), under)
        page.closeSession()
        #expect(try chat().window == nil && seat.log.last == "leave")
        #expect(window.window.firstResponder === window.window)
    }

    // The two lists make room, and what you've asked for yourself stays.
    @Test func aNarrowWindowHasItUnderTheCode() throws {
        let window = try open(900)
        defer { window.window.close() }
        page.moveSession()
        window.window.layoutIfNeeded()
        #expect(window.split.listItem.isCollapsed && rect(window).width == 432)
        page.section = .files
        page.showSession()
        window.run(.notes)
        window.window.layoutIfNeeded()
        #expect(page.sessionPlace.isBeside && rect(window).width <= 348)
        window.run(.notes)
        window.run(.pullRequests)
        window.window.layoutIfNeeded()
        // There's just enough room for it beside one of the lists, and not beside both.
        #expect(!window.split.listItem.isCollapsed)
        #expect(page.sessionPlace.isBeside && rect(window).width >= 320)
        window.run(.fileList)
        window.window.layoutIfNeeded()
        #expect(!window.split.listItem.isCollapsed)
        #expect(!window.split.content.files.listItem.isCollapsed)
        expectEqual(page.sessionPlace, SessionPlace(isBeside: false, canMove: false))
        #expect(rect(window).minY == 0 && window.window.frame.width == 900)
    }

    // The keys of the window, and the ones that only the session has.
    @Test func whileItHasTheFocusTheKeysAreItsOwn() throws {
        let window = try open()
        defer { window.window.close() }
        let chat = try chat()
        #expect(window.window.firstResponder === chat && chat.focus == [true])
        for id in ["n", "j", "3", "Escape", "Space"] { try window.press(id) }
        #expect(chat.keys.count == 5 && chat.typed.count == 4)
        #expect(page.section == .overview && window.split.notesItem.isCollapsed)
        window.window.makeFirstResponder(nil)
        expectEqual(chat.focus, [true, false])
        try window.press("3")
        #expect(page.section == .files && chat.keys.count == 5)
    }

    // The rest of what you were typing to it is no key of the window, until you've stopped.
    @Test func aSessionThatEndsKeepsYourSentenceFromTheWindow() async throws {
        let window = try open()
        defer { window.window.close() }
        #expect(try window.window.firstResponder === chat())
        seat.session = nil
        await window.settle { window.split.session.pane.session == nil }
        for id in ["3", "p"] { try window.press(id) }
        #expect(page.section == .overview && window.split.notesItem.isCollapsed)
        window.strayKey = ProcessInfo.processInfo.systemUptime - 2
        try window.press("3")
        #expect(page.section == .files && window.strayKey == nil)
    }

    @Test func aSessionYouCloseLeavesTheKeysToTheWindow() throws {
        let window = try open()
        defer { window.window.close() }
        page.closeSession()
        try window.press("3")
        expectEqual(page.section, .files)
    }

    // The next session of the agent isn't one you've opened.
    @Test func onlyTheOneYouOpenedIsThere() async throws {
        let window = try open()
        defer { window.window.close() }
        seat.session?.state = .working
        expectEqual(page.session?.state, .working)
        seat.session = PageSession(id: try FakeSeat.id(2), state: .working)
        await window.settle { window.split.session.pane.session == nil }
        #expect(page.session == nil && seat.log == ["take", "leave"])
        page.openSession()
        try expectEqual(page.session?.id, FakeSeat.id(2))
        seat.session = nil
        await window.settle { window.split.session.pane.session == nil }
        page.openInMainWindow()
        expectEqual(seat.log.last, "main")
        // Without a place for it here, it opens there.
        workspace.links.seat = nil
        page.openSession()
        #expect(seat.log.filter { $0 == "main" }.count == 2 && page.session == nil)
    }

    @Test func discussPutsTheFindingInThePrompt() async throws {
        let commit = try #require(CommitID(String(repeating: "a", count: 40)))
        let place = FindingPlace(path: "Sources/File0.swift", line: 9, side: .right, startLine: 7)
        let finding = Finding(
            kind: .bug, place: place, body: "**Loses a row**\n\nThe last one.", onDiff: true)
        var run = ReviewRun(
            ReviewOutcome(
                recommendation: .requestChanges, reason: "", note: "", summary: "",
                findings: [finding]),
            id: "run", commit: commit, at: Workspace.now, diff: "",
            base: ReviewedBase(branch: "main", mergeBases: [commit]))
        run.findings = [SavedFinding(id: "one", finding)]
        workspace.review.keep(run)
        workspace.source.agent = AgentFacts()
        let window = try open()
        defer { window.window.close() }
        page.closeSession()
        #expect(page.canDiscuss)
        page.discuss("one")
        await page.putting?.value
        #expect(try page.session != nil && window.window.firstResponder === chat())
        expectEqual(
            seat.texts,
            [
                "About \u{201c}Loses a row\u{201d} (Sources/File0.swift:7-9): "
            ])
        #expect(page.sessionTrouble == nil)
        seat.refusal = .prompt
        page.discuss("one")
        await page.putting?.value
        expectEqual(page.sessionTrouble, "Answer Huginn first, then press Discuss again.")
        expectEqual(AgentText.about(nil, nil), "About the finding: ")
        seat.session = nil
        #expect(!page.canDiscuss)
    }

    @Test func theLineSaysWhatAMessageIsFor() throws {
        func hint(
            _ state: RowState, _ session: AgentFacts.Session = .open, isYours: Bool = false
        ) throws -> String? {
            var known = AgentWork.Known(now: Workspace.now)
            known.facts = AgentFacts(row: try AgentWorkTests.row(state), session: session)
            known.canOpenSession = true
            return try AgentText.hint(#require(AgentWork.make(known)), isYours: isYours)
        }
        try expectEqual(
            hint(.toReview(.reviewing)), "Messages sent now are included in the review.")
        try expectEqual(hint(.toReview(.reviewing), .needsYou), "Reply to continue the review.")
        try expectEqual(
            hint(.toReview(.newCommits)), "Huginn hasn\u{2019}t seen the latest commits.")
        try expectEqual(
            hint(.mine(.comments, .fixing(2)), isYours: true),
            "Messages sent now are included in the fixes.")
        #expect(try hint(.mine(.comments, .resolvingConflicts), isYours: true) == nil)
        #expect(try hint(.toReview(.waitingForYou)) == nil)
    }

    // It's there once you've talked with the agent, and does nothing while the agent is busy.
    @Test func theFindingsCanBeUpdatedAfterATalk() throws {
        workspace.source.agent = AgentFacts()
        page.open(try Workspace.key(1))
        workspace.source.agent?.update = FindingsUpdate(canStart: true)
        #expect(page.findingsUpdate == nil)
        page.openSession()
        workspace.source.agent?.update = nil
        page.updateFindings()
        workspace.source.agent?.update = FindingsUpdate(canStart: false)
        page.updateFindings()
        #expect(page.findingsUpdate != nil && workspace.commands.isEmpty)
        workspace.source.agent?.update = FindingsUpdate(canStart: true)
        page.updateFindings()
        expectEqual(workspace.commands, [.updateFindings(try Workspace.key(1))])
        workspace.links.readsOnly = true
        #expect(page.findingsUpdate == nil)
    }

    // Without a talk it's only there for what came of the last one, or for one that failed.
    @Test func anUpdateIsThereForWhatItSays() throws {
        workspace.source.agent = AgentFacts()
        page.open(try Workspace.key(1))
        page.openSession()
        workspace.source.agent?.update = FindingsUpdate(canStart: true, hasTalked: false)
        #expect(page.findingsUpdate == nil)
        workspace.source.agent?.update?.change = FindingsChange()
        #expect(page.findingsUpdate != nil)
        workspace.source.agent?.update?.change = nil
        workspace.source.agent?.update?.hasFailed = true
        #expect(page.findingsUpdate != nil)
    }
}
