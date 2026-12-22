import AppKit
import BifrostReviews
import BifrostTestSupport
import Foundation
import Observation
import Testing

@testable import BifrostKeyboard
@testable import BifrostWindows

// A review window that never shows, on a list and files that the test makes.
@MainActor
final class Workspace {
    @MainActor
    @Observable
    final class Source {
        var list = ReviewList(phase: .on, lastPoll: Workspace.now)
    }

    struct NotThere: Error {}

    static let now = Date(timeIntervalSince1970: 1_794_312_000)

    let source = Source()
    let links = ReviewPageLinks()
    let clock = ManualClock()
    let page: ReviewPage
    private(set) var opened: [PRKey] = []
    private(set) var commands: [ReviewsCommand] = []
    // The paths whose diff can't be loaded.
    var unloadable: Set<String> = []
    var files = 3
    var linesOfAFile = 120

    init(rows: Int = 5) throws {
        UITestApp.prepare()
        page = ReviewPage(links: links, clock: clock, now: { Workspace.now }, zone: .gmt)
        source.list.queue = try Self.queue(1...rows)
        links.list = { [source] in source.list }
        links.opened = { [weak self] in self?.opened.append($0) }
        links.run = { [weak self] in self?.commands.append($0) }
        links.now = { try Self.facts($0) }
        links.compare = { [weak self] now, scope in
            guard let self else { throw NotThere() }
            return Self.comparison(now, scope, files: self.files)
        }
        links.diff = { [weak self] file, _ in
            guard let self, !unloadable.contains(file.path) else { throw NotThere() }
            return try Self.diff(linesOfAFile)
        }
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

    static func comparison(
        _ now: PRNow, _ scope: ReviewScope = .all, files: Int
    ) -> Comparison {
        Comparison(
            scope: scope,
            bases: FullBases(
                head: now.head, tip: now.tip,
                base: ReviewedBase(branch: now.target, mergeBases: [now.tip])),
            files: (0..<files).map {
                ChangedFile(path: "Sources/File\($0).swift", old: nil, new: now.head.hex)
            }, says: .all, target: .same)
    }

    // A file that's all new.
    static func diff(_ lines: Int) throws -> FileDiff {
        try #require(
            FileDiff(
                old: [], new: (1...lines).map { "let line\($0) = \($0)" },
                changes: [LineChange(old: 1..<1, new: 1..<(lines + 1))]))
    }

    func window() -> ReviewWindow {
        let made = ReviewWindow(page: page, show: .none, remembers: false)
        // A test never orders a window front.
        made.present = { _, _ in }
        made.showSheet = { _ in }
        made.closeSheet = { _ in }
        made.show()
        made.window.layoutIfNeeded()
        return made
    }
}

extension ReviewWindow {
    var listTable: RowTable { split.list.list }

    // The table of the code, once there is one.
    var code: RowTable? {
        (split.content.files.code as? NSTableView)?.enclosingScrollView as? RowTable
    }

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
            code?.inSight().contains { $0.row.id.hasPrefix("line:") } == true
                && page.comparisonShown != nil
        }
    }
}
