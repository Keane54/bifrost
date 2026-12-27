// The menus in the bar of Files (docs/behaviour/review-window.md, "Files"). Most of what was in the
// bar is in one of them, so these check that it's all there and does what it says.
import AppKit
import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

@MainActor
@Suite("the menus of Files", .testTimeLimit)
struct FilesMenuTests {
    private let workspace: Workspace
    private var page: ReviewPage { workspace.page }
    private var files: FilesPage { workspace.page.files }

    init() throws {
        UITestApp.prepare()
        workspace = try Workspace()
    }

    // Reviewed before, with these commits since.
    private func load(_ titles: [String] = []) async throws {
        if !titles.isEmpty {
            workspace.reviewed = [try Workspace.key(1)]
            let commits = try Workspace.newCommits(titles)
            workspace.links.compare = { now, scope in
                var made = Workspace.comparison(now, scope, files: 3)
                if scope == .sinceReview {
                    made.says = .since
                    made.commits = commits
                }
                return made
            }
            workspace.links.compareCommit = { pr, _ in
                Workspace.comparison(try Workspace.facts(pr), files: 2)
            }
        }
        page.open(try Workspace.key(1))
        page.section = .files
        await files.loading?.value
        await files.counting?.value
    }

    private func press(_ title: String, in menu: NSMenu) throws {
        let item = try #require(menu.items.first { $0.title == title }, "no \(title)")
        #expect(item.isEnabled)
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
    }

    private func on(_ menu: NSMenu) -> [String] {
        menu.items.filter { $0.state == .on }.map(\.title)
    }

    @Test func theComparisonsSayWhatIsLeftAndSwitch() async throws {
        try await load(["One"])
        expectEqual(on(FilesMenu.comparison(page)), ["Since your review"])
        files.toggleViewed("Sources/File0.swift", goes: false)
        let left = FilesMenu.comparison(page).items.compactMap(\.badge?.stringValue)
        expectEqual(left, files.leftLines.map(\.text))
        try press("All changes", in: FilesMenu.comparison(page))
        await files.loading?.value
        #expect(!files.isSince)
        expectEqual(on(FilesMenu.comparison(page)), ["All changes"])
        // The two versions are there to read.
        let versions = try #require(files.commits)
        #expect(FilesMenu.comparison(page).items.contains { $0.title == versions && !$0.isEnabled })
    }

    // Without a review there's nothing to choose between.
    @Test func aNewPullRequestHasOneComparison() async throws {
        try await load()
        let menu = FilesMenu.comparison(page)
        expectEqual(on(menu), ["All changes"])
        #expect(!menu.items.contains { $0.title == "Since your review" })
    }

    // One that can't be compared with your review says so in Files, and can't be chosen.
    @Test func aReviewThatIsGoneCannotBeChosen() async throws {
        workspace.reviewed = [try Workspace.key(1)]
        workspace.links.compare = { now, scope in
            var made = Workspace.comparison(now, .all, files: 3)
            if scope == .sinceReview { made.says = .versionGone }
            return made
        }
        try await load()
        let since = FilesMenu.comparison(page).items.first { $0.title == "Since your review" }
        #expect(since?.isEnabled == false && since?.state == .off)
    }

    // All of them can be reached, however many there are.
    @Test func everyNewCommitIsThere() async throws {
        let titles = (1...9).map { "Commit \($0)" }
        try await load(titles)
        let menu = FilesMenu.comparison(page)
        let more = try #require(menu.items.compactMap(\.submenu).first)
        let all = (menu.items + more.items).map(\.title).filter { titles.contains($0) }
        expectEqual(all, titles)
        try press("Commit 9", in: more)
        await page.steps.loading?.value
        expectEqual(page.steps.open?.title, "Commit 9")
    }

    // Only what the filter shows, as without one that's the whole pull request.
    @Test func aFilterCanBeMarked() async throws {
        try await load()
        func mark() -> NSMenuItem? {
            FilesMenu.comparison(page).items.first { $0.title.hasPrefix("Mark ") }
        }
        #expect(mark() == nil)
        files.filter = "File1"
        try press(try #require(mark()).title, in: FilesMenu.comparison(page))
        expectEqual(files.viewed.keys.sorted(), ["Sources/File1.swift"])
        #expect(mark() == nil)
    }

    @Test func viewHasTheRest() async throws {
        try await load(["One"])
        var pressed: [String] = []
        page.toggleFiles = { pressed.append("files") }
        page.toggleOnlyCode = { pressed.append("code") }
        let isSide = files.choices.sideBySide
        try press(isSide ? "One column" : "Side by side", in: FilesMenu.view(page))
        #expect(files.choices.sideBySide != isSide)
        try press("Hide viewed files", in: FilesMenu.view(page))
        try press("By path", in: FilesMenu.view(page))
        #expect(files.hidesViewed && files.choices.byPath)
        #expect(on(FilesMenu.view(page)).contains("By path"))
        try press("File list", in: FilesMenu.view(page))
        try press("Only the code", in: FilesMenu.view(page))
        expectEqual(pressed, ["files", "code"])
        // A commit by itself has no list and nothing to mark.
        page.show(commit: try #require(page.steps.neighbour(1)))
        let titles = FilesMenu.view(page).items.filter { !$0.isSeparatorItem }.map(\.title)
        expectEqual(titles, ["One column", "Side by side", "Only the code"])
    }

    // A key in a menu is the one the window has for the same thing.
    @Test func theKeysAreTheWindows() async throws {
        try await load(["One"])
        page.show(commit: try #require(page.steps.neighbour(1)))
        page.steps.close()
        let menus = [FilesMenu.comparison(page), FilesMenu.view(page)]
        for item in menus.flatMap(\.items) where !item.keyEquivalent.isEmpty {
            #expect(item.keyEquivalentModifierMask.isEmpty, "\(item.title)")
        }
        let keys = menus.flatMap(\.items).map(\.keyEquivalent).filter { !$0.isEmpty }
        expectEqual(keys.sorted(), [".", "f", "h", "s", "u", "}"])
    }

    // The button says which comparison it is and what's left in it, down to the narrowest window.
    @Test(arguments: [900.0, 380])
    func theBarSaysWhatIsLeft(_ width: Double) async throws {
        try await load(["One"])
        let bar = hosted(FilesBar(page: page), NSSize(width: width, height: 40))
        defer { bar.close() }
        let host = try #require(bar.contentView)
        await waitUntil { host.element("Since your review") != nil }
        let button = try #require(host.element("Since your review"))
        let value: Any? = button.accessibilityValue?() ?? nil
        expectEqual(value as? String, "3 left")
        let end = try #require(host.element("View")?.accessibilityFrame?())
        #expect(end.maxX <= (bar.frame.maxX) + 0.5)
    }
}
