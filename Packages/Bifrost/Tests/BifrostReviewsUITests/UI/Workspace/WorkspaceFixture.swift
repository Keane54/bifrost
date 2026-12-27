import AppKit
import BifrostTestSupport
import Foundation
import Observation
import SwiftUI
import Testing

@testable import BifrostKeyboard
@testable import BifrostReviews
@testable import BifrostReviewsUI
@testable import BifrostWindows

// A review window that never shows, on a list and files that the test makes.
@MainActor
final class Workspace {
    @MainActor
    @Observable
    final class Source {
        var list = ReviewList(phase: .on, lastPoll: Workspace.now)
        var reviews: [PRKey: SavedReview] = [:]
        var trouble: DraftTrouble?
        var rules = ReviewRules()
        // No agent, as most of these tests are without one.
        var agent: AgentFacts?
        // The time the page goes by.
        @ObservationIgnored var time = Workspace.now
    }

    struct NotThere: Error {}

    nonisolated static let now = Date(timeIntervalSince1970: 1_794_312_000)

    let source = Source()
    let links = ReviewPageLinks()
    let clock = ManualClock()

    // Stays on a pull request until its repository is asked for.
    func stay() async {
        await clock.waitForSleepers(1)
        clock.advance(by: RepositoryCopy.delay)
    }

    let page: ReviewPage
    private(set) var opened: [PRKey] = []
    private(set) var seen: [Date] = []
    private(set) var commands: [ReviewsCommand] = []
    // The paths whose diff can't be loaded.
    var unloadable: Set<String> = []
    var files = 3
    var linesOfAFile = 120
    // What's saved of the review of the first one, and the ones you've reviewed before.
    var review: SavedReview {
        get { source.reviews[first] ?? SavedReview() }
        set { source.reviews[first] = newValue }
    }
    private let first: PRKey
    var reviewed: Set<PRKey> = []
    var matches: [LineMatch] = []
    // What GitHub says about whichever pull request is open.
    var head: PRHead
    var talk: FullPR
    // Files git was too slow for.
    var unread: Set<String> = []
    private(set) var kept: [ReviewChoices] = []
    private(set) var asked: [ReviewScope] = []

    init(rows: Int = 5) throws {
        UITestApp.prepare()
        first = try Self.key(1)
        let commit = try #require(CommitID(String(repeating: "a", count: 40)))
        head = PRHead(read: HeadRead(author: "user-a", head: commit))
        talk = FullPR(key: try Self.key(1), author: "user-a", headSHA: commit)
        page = ReviewPage(links: links, clock: clock, now: { [source] in source.time }, zone: .gmt)
        source.list.queue = try Self.queue(1...rows)
        links.list = { [source] in source.list }
        links.opened = { [weak self] in
            self?.opened.append($0)
            self?.seen.append($1)
        }
        links.run = { [weak self] in self?.commands.append($0) }
        links.head = { [weak self] _ in
            guard let self else { throw NotThere() }
            return head
        }
        links.talk = { [weak self] _ in
            guard let self else { throw NotThere() }
            return talk
        }
        links.now = { pr, head in
            PRNow(
                key: pr, head: head.read.head, target: head.read.baseRef,
                tip: try Self.facts(pr).tip)
        }
        links.compare = { [weak self] now, scope in
            guard let self else { throw NotThere() }
            asked.append(scope)
            return Self.comparison(now, scope, files: self.files, unread: unread)
        }
        links.diff = { [weak self] _, file, _ in
            guard let self, !unloadable.contains(file.path) else { throw NotThere() }
            return try Self.diff(linesOfAFile)
        }
        links.diffSince = { _, _, _ in ViewedDiff(diff: try Self.diff(2), whole: nil) }
        links.find = { [weak self] _, _, _ in FindAnswer(matches: self?.matches ?? []) }
        links.hasReview = { [weak self] in self?.reviewed.contains($0) ?? false }
        links.saved = { [source] in source.reviews[$0] ?? SavedReview() }
        links.type = { [source] in $1(&source.reviews[$0, default: SavedReview()]) }
        links.draftTrouble = { [source] _ in source.trouble }
        links.rules = { [source] in source.rules[$0] }
        links.changeRules = { [source] in $0(&source.rules) }
        links.agent = { [source] _ in source.agent }
        links.keep = { [weak self] in self?.kept.append($0) }
    }

    static func key(_ number: Int) throws -> PRKey {
        try #require(PRKey(text: "Owner/repo#\(number)"))
    }

    static func row(_ number: Int, _ group: PRGroup = .needsAttention) throws -> PRQueueRow {
        PRQueueRow(
            id: try key(number), group: group, title: "Change \(number)", author: "user-a",
            reason: PRReason("Review requested", at: now.addingTimeInterval(-2400)))
    }

    static func queue(_ numbers: some Sequence<Int>) throws -> PRQueue {
        PRQueue(try numbers.map { try row($0) })
    }

    static func facts(_ pr: PRKey, target: String = "main") throws -> PRNow {
        PRNow(
            key: pr, head: try #require(CommitID(String(repeating: "a", count: 40))),
            target: target, tip: try #require(CommitID(String(repeating: "b", count: 40))))
    }

    // lines: what changed in each of them, which gives it a size.
    static func comparison(
        _ now: PRNow, _ scope: ReviewScope = .all, files: Int, unread: Set<String> = [],
        lines: LineChange? = nil
    ) -> Comparison {
        let files = (0..<files).map {
            ChangedFile(
                path: "Sources/File\($0).swift", old: nil, new: now.head.hex,
                hunks: [Hunk(left: nil, right: 1...100)])
        }
        let shown = files.compactMap { file -> (String, ComparedFile)? in
            guard let lines else { return nil }
            var made = ComparedFile(
                RawEntry(path: file.path, new: file.new, changedType: false), [])
            made.changes = [lines]
            return (file.path, made)
        }
        return Comparison(
            scope: scope,
            bases: FullBases(
                head: now.head, tip: now.tip,
                base: ReviewedBase(branch: now.target, mergeBases: [now.tip])),
            files: files, says: .all, target: .same, from: now.head.hex,
            shown: Dictionary(uniqueKeysWithValues: shown), unread: unread)
    }

    // Commits that came after your review, each on top of the one before it.
    nonisolated static func newCommits(
        _ titles: [String], isReplaced: Bool = false
    ) throws -> NewCommits {
        let ids = try (0...titles.count).map {
            try #require(CommitID(String(repeating: "\($0)", count: 40)))
        }
        return NewCommits(
            titles.enumerated().map { at, title in
                NewCommit(
                    id: ids[at + 1], parent: ids[at], title: title, author: "user-a",
                    at: now.addingTimeInterval(-7200))
            }, from: ids[0], to: ids[titles.count], isReplaced: isReplaced)
    }

    // A file that's all new.
    static func diff(_ lines: Int) throws -> FileDiff {
        try #require(
            FileDiff(
                old: [], new: (1...lines).map { "let line\($0) = \($0)" },
                changes: [LineChange(old: 1..<1, new: 1..<(lines + 1))]))
    }

    // The next look at GitHub, and the reads that come after it.
    func poll(waits: Bool = true) async {
        source.list.lastPoll = source.list.lastPoll?.addingTimeInterval(60)
        page.facts.follow()
        guard waits else { return }
        _ = try? await page.facts.headRead?.value
        await page.facts.talkRead?.value
    }

    func window(present: @escaping @MainActor (NSWindow) -> Void = { _ in }) -> ReviewWindow {
        let made = ReviewWindow(page: page, show: .none, remembers: false)
        // A test never orders a window front.
        made.present = { window, _ in present(window) }
        made.showSheet = { _ in }
        made.closeSheet = { _ in }
        made.show()
        made.window.layoutIfNeeded()
        return made
    }
}

// For the items of the menu that are Bifrost's own, which these tests don't choose.
@MainActor
private final class NoMenuTarget: NSObject, MainMenuTarget {
    func runMenuItem(_ sender: NSMenuItem) {}
}

extension CodeView {
    // Lines of code are there to see.
    var hasLines: Bool { code.subviews.contains { $0 is CodeCell && !$0.isHidden } }
}

extension ReviewWindow {
    var listTable: RowTable { split.list.list }

    // The code, once there is any.
    var code: CodeView? { split.content.files.code?.enclosingScrollView as? CodeView }

    // Presses the key in the window, as the keyboard would.
    func press(
        _ id: String, _ mods: Set<USKeyboard.Mod> = [], isRepeat: Bool = false,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let event = try #require(
            USKeyboard.keyEvent(
                down: true, id: id, mods: mods, isRepeat: isRepeat, window: window),
            sourceLocation: sourceLocation)
        UITestApp.send(event, to: window)
    }

    // Presses the key with the app's menu there, which gets a key with Cmd before the window does.
    // False when no item of the menu took it.
    @discardableResult
    func pressInMenu(
        _ id: String, _ mods: Set<USKeyboard.Mod>,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> Bool {
        let event = try #require(
            USKeyboard.keyEvent(down: true, id: id, mods: mods, isRepeat: false, window: window),
            sourceLocation: sourceLocation)
        let target = NoMenuTarget()
        let menu = MainMenu.build(
            MenuModel.make(appName: "Bifrost Dev", keys: .defaults), target: target)
        return withExtendedLifetime(target) {
            UITestApp.asKeyWindow(window) { menu.performKeyEquivalent(with: event) }
        }
    }

    // A window that isn't on a screen has no display cycle, so the wait does the layout.
    @discardableResult
    func settle(
        sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool
    ) async -> Bool {
        await waitUntil(sourceLocation: sourceLocation) {
            window.layoutIfNeeded()
            return condition()
        }
    }

    // Opens the pull request on its files and waits for the first lines of code.
    func openFiles(_ pr: PRKey) async {
        page.open(pr)
        page.section = .files
        await settle {
            code?.hasLines == true
                && page.comparisonShown != nil
        }
    }
}

// A part of the window by itself, for the buttons in it that SwiftUI draws. It doesn't give a test
// the ones in a scroll view, so that can't be around it.
@MainActor
func hosted(_ view: some View, _ size: NSSize) -> NSWindow {
    let window = SnapshotWindow(
        contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
        rootView: view.environment(\.accessibilityEnabled, true))
    return window
}

extension NSView {
    // By its label, or by its value when it's a text. SwiftUI's elements answer these calls without
    // declaring the protocol.
    func element(_ text: String) -> AnyObject? { elements(text).first }

    func elements(_ text: String) -> [AnyObject] {
        elements { item in
            let value: Any? = item.accessibilityValue?() ?? nil
            return (item.accessibilityLabel?() ?? nil) == text || value as? String == text
        }
    }

    func elements(where isOne: (AnyObject) -> Bool) -> [AnyObject] {
        layoutSubtreeIfNeeded()
        var next: [AnyObject] = [self]
        var found: [AnyObject] = []
        while let item = next.popLast() {
            if isOne(item) { found.append(item) }
            next += ((item.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }
        }
        return found
    }
}
