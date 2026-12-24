import BifrostReviews
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostWindows

// Files without a window (docs/behaviour/review-window.md, "Files"): what's viewed, what a filter
// and another comparison leave alone, and find.
@Suite("files page", .testTimeLimit)
@MainActor
struct FilesPageTests {
    private func loaded(_ workspace: Workspace) async throws -> FilesPage {
        workspace.page.open(try Workspace.key(1))
        workspace.page.section = .files
        await workspace.page.files.loading?.value
        expectEqual(workspace.page.files.changes, .shown)
        return workspace.page.files
    }

    private func path(_ number: Int) -> String { "Sources/File\(number).swift" }

    // The same files with a new version of one of them.
    private func pushed(_ number: Int, _ scope: ReviewScope = .all) throws -> Comparison {
        var comparison = Workspace.comparison(
            try Workspace.facts(try Workspace.key(1)), scope, files: 3)
        comparison.files[number].new = String(repeating: "c", count: 40)
        return comparison
    }

    private func match(_ file: Int, _ line: Int) -> LineMatch {
        LineMatch(at: LinePlace(path: path(file), side: .right, line: line), columns: 0..<3)
    }

    // MARK: - Viewed

    @Test func aMarkIsSavedAndFoldsTheFile() async throws {
        let workspace = try Workspace()
        let files = try await loaded(workspace)
        files.markAndGoOn()
        expectEqual(workspace.review.viewed.keys.sorted(), [path(0)])
        #expect(files.shown[0].folded && files.current == path(1))
        expectEqual(FilesText.remaining(files.rows.toView), "2 of 3 files remaining")
        files.toggleViewed(path(0))
        #expect(workspace.review.viewed.isEmpty && !files.shown[0].folded)
        // It's there again when you come back.
        files.markViewed([path(0), path(1), path(2)])
        workspace.page.open(try Workspace.key(2))
        workspace.page.open(try Workspace.key(1))
        await files.loading?.value
        expectEqual(FilesText.remaining(files.rows.toView), "All files viewed")
        #expect(files.shown.allSatisfy { $0.folded })
    }

    // The button under the last file is only there while it leads to another one.
    @Test func theNextFileIsOnlyThereWhenThereIsOne() async throws {
        let workspace = try Workspace()
        let files = try await loaded(workspace)
        files.go(to: path(2))
        #expect(files.hasNext)
        files.goToNext()
        expectEqual(files.current, path(0))
        files.markAndGoOn()
        files.markAndGoOn()
        #expect(files.current == path(2) && !files.hasNext)
        // Nothing happens then, and with only one file there's never another.
        files.goToNext()
        expectEqual(files.current, path(2))
        let one = try Workspace()
        one.files = 1
        #expect(try await !loaded(one).hasNext)
    }

    @Test func aPushTakesOnlyTheMarkOfWhatItChanged() async throws {
        let workspace = try Workspace()
        let files = try await loaded(workspace)
        files.markViewed([path(0), path(1)])
        files.show(try pushed(1))
        expectEqual(files.rows.rows.map(\.viewed), [.yes, .not(.changed), .no])
        expectEqual(files.shown.map(\.folded), [true, false, false])
        // Only what changed since, and then all of it again.
        files.showSinceViewed(path(1), true)
        await files.diffs[path(1)]?.value
        expectEqual(files.shown[1].diff?.lineCount(.right), 2)
        // The viewer has asked for it already and doesn't again.
        files.showSinceViewed(path(1), false)
        await files.diffs[path(1)]?.value
        expectEqual(files.shown[1].diff?.lineCount(.right), 120)
    }

    // A file is in one state, and taking the mark off one that was updated says that again.
    @Test func aFileThatWasUpdatedStaysThatUntilYouViewIt() async throws {
        let workspace = try Workspace()
        let files = try await loaded(workspace)
        func state(_ number: Int) throws -> FilesText.ViewedState {
            FilesText.ViewedState(try #require(files.row(path(number))).viewed)
        }
        #expect(try state(0) == .notViewed && state(1) == .notViewed)
        files.markViewed([path(1)])
        try expectEqual(state(1), .viewed)
        files.show(try pushed(1))
        #expect(try state(1) == .updated && files.hasUpdate(try #require(files.row(path(1)))))
        #expect(try state(1).word == "Updated since viewed" && state(1).short == "Updated")
        files.toggleViewed(path(1))
        try expectEqual(state(1), .viewed)
        files.toggleViewed(path(1))
        try expectEqual(state(1), .updated)
        // One you've only marked by mistake is as it was.
        files.toggleViewed(path(0))
        files.toggleViewed(path(0))
        try expectEqual(state(0), .notViewed)
    }

    // Only Shift+V goes to the file. Your line stays where it is with all the others.
    @Test func aMarkFromTheListLeavesTheCodeAlone() async throws {
        let workspace = try Workspace()
        let files = try await loaded(workspace)
        files.go(to: path(0))
        let jump = files.jump
        files.toggleViewed(path(2))
        files.markViewed([path(1)])
        #expect(files.jump == jump && files.current == path(0))
        expectEqual(workspace.review.viewed.count, 2)
        files.toggleViewed(path(0), goes: true)
        #expect(files.jump != jump && files.current == path(0))
    }

    @Test func aFileNobodySawIsNotMarked() async throws {
        let workspace = try Workspace()
        workspace.unloadable = [path(0)]
        workspace.unread = [path(1)]
        let files = try await loaded(workspace)
        files.heard(.needs(path: path(0)))
        await files.diffs[path(0)]?.value
        files.markAndGoOn()
        expectEqual(files.current, path(1))
        files.markAndGoOn()
        files.toggleViewed(path(1))
        files.markViewed([path(0), path(1)])
        #expect(workspace.review.viewed.isEmpty && files.current == path(2))
        // Once it's here, it's like any other.
        files.heard(.needs(path: path(1)))
        await files.diffs[path(1)]?.value
        files.toggleViewed(path(1))
        expectEqual(workspace.review.viewed.keys.sorted(), [path(1)])
    }

    // The mark that comes back is of the version before, so the file has something to read.
    @Test func takingBackAMarkOpensWhatHasChanged() async throws {
        let workspace = try Workspace()
        // From an earlier day, as Cmd+Z takes back everything of one turn of the run loop.
        let old = Workspace.comparison(try Workspace.facts(try Workspace.key(1)), files: 1)
        workspace.review.viewed[path(0)] = old.files[0].mark
        let files = try await loaded(workspace)
        expectEqual(files.rows.rows[0].viewed, .yes)
        files.show(try pushed(0))
        files.toggleViewed(path(0))
        #expect(files.shown[0].folded)
        files.undo.undo()
        #expect(files.rows.rows[0].viewed == .not(.changed) && !files.shown[0].folded)
    }

    // With Hide Viewed on, the file you've marked without going on stays until you do.
    @Test func hideViewedLeavesTheOneYouAreAt() async throws {
        let workspace = try Workspace()
        let files = try await loaded(workspace)
        files.hidesViewed = true
        files.toggleViewed(path(0))
        expectEqual(files.shown.count, 3)
        files.nextFile(1)
        #expect(files.shown.map(\.path) == [path(1), path(2)] && files.current == path(1))
        #expect(files.hidesSome && FilesText.hidden(files.rows) == "Showing 2 of 3")
        expectEqual(files.allRows.map(\.path), [path(0), path(1), path(2)])
        files.markAndGoOn()
        files.markAndGoOn()
        files.showAll()
        #expect(files.shown.count == 3 && !files.hidesSome)
        expectEqual(workspace.review.viewed.count, 3)
    }

    // No key may act on a file that's hidden.
    @Test func aFilterMovesYouToAFileThatShows() async throws {
        let workspace = try Workspace()
        let files = try await loaded(workspace)
        files.go(to: path(0))
        files.filter = "file2"
        #expect(files.current == path(2) && files.rows.toView.files == 3)
        files.markAndGoOn()
        expectEqual(workspace.review.viewed.keys.sorted(), [path(2)])
        files.filter = "nothing"
        #expect(files.current == nil)
        files.markAndGoOn()
        expectEqual(workspace.review.viewed.count, 1)
        // The code comes back at your file, and not at wherever it last jumped to.
        let jump = files.jump
        files.filter = ""
        #expect(files.jump != jump && files.jump?.to == .file(path(2)))
    }

    // MARK: - The comparison

    // A repository that isn't here yet is copied as soon as you open the pull request. Files waits
    // for it and says so, and a copy that failed can be tried again.
    @Test func aMissingRepositoryIsCopiedFirst() async throws {
        let workspace = try Workspace()
        let gate = TestSignal()
        workspace.links.hasCopy = { _ in false }
        workspace.links.copyRepository = { _ in
            _ = await gate.value(within: testWaitLimit)
            throw RepoError.git("No room")
        }
        let files = workspace.page.files
        workspace.page.open(try Workspace.key(1))
        await waitUntil { files.isCopying }
        await workspace.stay()
        #expect(files.changes == .none)
        workspace.page.section = .files
        #expect(files.changes == .loading && workspace.asked.isEmpty)
        gate.send()
        await files.loading?.value
        #expect(files.changes == .failed && files.problem == "No room" && !files.isCopying)
        #expect(workspace.asked.isEmpty)
        workspace.links.copyRepository = { _ in }
        files.load()
        await workspace.stay()
        await files.loading?.value
        #expect(files.changes == .shown && !files.isCopying)
    }

    // The arrow keys open each pull request on the way. Only the one you stay on is copied.
    @Test func goingDownTheListCopiesOnlyWhereYouStop() async throws {
        let workspace = try Workspace()
        let copied = Recorder<PRKey>()
        workspace.links.hasCopy = { _ in false }
        workspace.links.copyRepository = { copied.record($0) }
        let files = workspace.page.files
        for number in 1...3 {
            workspace.page.open(try Workspace.key(number))
            await waitUntil { files.isCopying }
        }
        await workspace.stay()
        await waitUntil { !files.isCopying }
        expectEqual(copied.values, [try Workspace.key(3)])
    }

    // Files says how far it is. Cancel ends it, and Try again starts anew.
    @Test func aCopyShowsItsProgressAndCanBeCancelled() async throws {
        let workspace = try Workspace()
        let gate = TestSignal()
        let cancelled = Recorder<PRKey>()
        workspace.links.hasCopy = { _ in false }
        workspace.links.copyRepository = { _ in _ = await gate.value(within: testWaitLimit) }
        workspace.links.copyProgress = { _ in .receiving(40) }
        workspace.links.cancelCopy = {
            cancelled.record($0)
            gate.send()
        }
        let files = workspace.page.files
        workspace.page.open(try Workspace.key(1))
        workspace.page.section = .files
        await waitUntil { files.isCopying }
        await workspace.stay()
        expectEqual(files.copyLine, "Copying the repository\u{2026} 40%")
        let loading = files.loading
        files.cancelCopy()
        await loading?.value
        expectEqual(cancelled.values, [try Workspace.key(1)])
        #expect(files.changes == .failed && files.copyLine == nil)
        expectEqual(files.problem, "You cancelled the copy of the repository.")
        workspace.links.copyRepository = { _ in }
        files.load()
        await workspace.stay()
        await files.loading?.value
        expectEqual(files.changes, .shown)
        expectEqual(FilesText.copying(nil), "Copying the repository\u{2026}")
        expectEqual(FilesText.copying(.finishing), "Copying the repository\u{2026} almost done")
    }

    // Somebody pushes while you read. Nothing moves until you say so.
    @Test func aPushIsSaidAndWaitsForYou() async throws {
        let workspace = try Workspace()
        workspace.reviewed = [try Workspace.key(1)]
        let files = try await loaded(workspace)
        #expect(files.news == nil)
        let old = try #require(files.comparison?.bases.head)
        let new = try #require(CommitID(String(repeating: "c", count: 40)))
        workspace.head.read.head = new
        await workspace.poll()
        expectEqual(files.news?.text, "New commit ccccccc")
        expectEqual(files.news?.button, "View latest commit")
        // Another scope is still of the commit you were reading.
        files.toggleScope()
        await files.loading?.value
        #expect(files.comparison?.bases.head == old && files.news != nil)
        files.load(latest: true)
        await files.loading?.value
        #expect(files.comparison?.bases.head == new && files.news == nil && !files.isSince)
    }

    @Test func aChangedTargetIsSaidToo() async throws {
        let workspace = try Workspace()
        let files = try await loaded(workspace)
        workspace.head.read.baseRef = "release"
        await workspace.poll()
        expectEqual(files.news?.text, "Target changed from main to release.")
        expectEqual(files.news?.button, "Review changes")
        workspace.head.read.head = try #require(CommitID(String(repeating: "c", count: 40)))
        await workspace.poll()
        expectEqual(files.news?.text, "New commit ccccccc. Target changed from main to release.")
        // A read that fails doesn't take it back.
        workspace.links.head = { _ in throw GitHubError.timedOut }
        await workspace.poll()
        expectEqual(files.news?.commit, "ccccccc")
        files.load(latest: true)
        await files.loading?.value
        #expect(files.couldntChange && files.comparison?.bases.base.branch == "main")
    }

    // MARK: - Going back

    // The kept one stands there while GitHub's asked, and it's the answer when nothing was pushed.
    @Test func theLastComparisonIsUpAtOnce() async throws {
        let workspace = try Workspace()
        let (one, two) = (try Workspace.key(1), try Workspace.key(2))
        let files = try await loaded(workspace)
        workspace.page.open(two)
        await files.loading?.value
        expectEqual(workspace.asked.count, 2)

        let (head, gate) = (workspace.links.head, TestSignal())
        workspace.links.head = {
            _ = await gate.value(within: testWaitLimit)
            return try await head($0)
        }
        await workspace.poll(waits: false)
        workspace.page.open(one)
        await waitUntil { files.changes == .shown }
        #expect(files.isLoading && files.comparison?.files.count == 3)
        gate.send()
        await files.loading?.value
        #expect(!files.isLoading && workspace.asked.count == 2)

        // After a push it stays up until the new one's there, and that one is kept then.
        workspace.page.open(two)
        await files.loading?.value
        await workspace.poll()
        let commit = try #require(CommitID(String(repeating: "c", count: 40)))
        workspace.head.read.head = commit
        workspace.page.open(one)
        await files.loading?.value
        #expect(files.comparison?.bases.head == commit && workspace.asked.count == 3)
        #expect(files.news == nil)
    }

    @Test func onlyTheLastFewAreKeptAndNoneForAnotherReview() async throws {
        let workspace = try Workspace(rows: 7)
        let files = try await loaded(workspace)
        workspace.review.unreadReview = Workspace.now
        for number in [2, 1, 3, 4, 5, 6] {
            workspace.page.open(try Workspace.key(number))
            await files.loading?.value
        }
        // The first one was compared again after your review.
        expectEqual(workspace.asked.count, 7)
        for number in [3, 1] {
            workspace.page.open(try Workspace.key(number))
            await files.loading?.value
        }
        expectEqual(workspace.asked.count, 7)
        workspace.page.open(try Workspace.key(2))
        await files.loading?.value
        expectEqual(workspace.asked.count, 8)
    }

    @Test func aPushThatDropsYourFileTakesYouToTheNext() async throws {
        let files = try await loaded(Workspace())
        files.go(to: path(0))
        var next = try pushed(1)
        next.bases = FullBases(
            head: try #require(CommitID(String(repeating: "c", count: 40))), tip: next.bases.tip,
            base: next.bases.base)
        next.files.removeFirst()
        files.show(next)
        expectEqual(files.current, path(1))
    }

    // Each number has the name of its comparison, whichever of the two is up.
    @Test func bothNumbersAreThereInBothComparisons() async throws {
        let workspace = try Workspace()
        workspace.reviewed = [try Workspace.key(1)]
        let commits = try Workspace.newCommits(["One", "Two"])
        workspace.links.compare = { now, scope in
            var made = Workspace.comparison(now, scope, files: 3)
            if scope == .sinceReview {
                made.says = .since
                made.commits = commits
                made.files[1].state = .unchanged
                made.files[2].state = .unchanged
            }
            return made
        }
        let both = [
            FilesText.Left(
                scope: .sinceReview, text: "1 file remaining",
                whole: "1 file remaining since your review",
                full: "1 file remaining since your review", isDone: false),
            FilesText.Left(
                scope: .all, text: "3 files remaining", whole: "3 files remaining in all changes",
                full: "3 files remaining in all changes", isDone: false),
        ]
        let files = try await loaded(workspace)
        #expect(files.isSince && files.leftLines == both && files.leftNow == both[0])
        expectEqual(files.newCommits?.count, 2)
        expectEqual(files.leftTip, both.map(\.whole).joined(separator: "\n"))
        files.toggleScope()
        await files.loading?.value
        #expect(!files.isSince && files.leftLines == both && files.leftNow == both[1])
        expectEqual(files.newCommits?.count, 2)
        files.markAndGoOn()
        expectEqual(files.leftLines.map(\.text), ["All files viewed", "2 of 3 files remaining"])
        expectEqual(files.leftNow?.whole, "2 of 3 files remaining in all changes")
        expectEqual(files.leftNow?.full, "2 files remaining in all changes")
        #expect(abs(files.shareViewed - 1.0 / 3) < 0.001)
        // What came before your newest review isn't what's new since that one.
        workspace.review.unreadReview = Workspace.now
        expectEqual(files.left, FilesLeft(all: .init(files: 2, total: 3)))
        #expect(files.newCommits == nil)
        files.load(.all)
        await files.loading?.value
        await files.counting?.value
        expectEqual(files.left?.sinceReview, .init(total: 1))
        // With one comparison there's nothing to tell apart.
        workspace.page.open(try Workspace.key(2))
        await files.loading?.value
        expectEqual(files.leftLines.map(\.full), ["3 files remaining"])
    }

    // Overview says what's left without anybody opening Files.
    @Test func aPageWithoutCodeCanAskForTheNumbers() async throws {
        let workspace = try Workspace()
        workspace.page.open(try Workspace.key(1))
        let files = workspace.page.files
        #expect(files.left == nil)
        files.loadSoon()
        await workspace.stay()
        await files.counting?.value
        await files.loading?.value
        expectEqual(files.left, FilesLeft(all: .init(files: 3, total: 3)))
        #expect(files.comparisonShown == nil)
    }

    @Test func aReviewedOneOpensWithWhatIsNew() async throws {
        let workspace = try Workspace()
        workspace.reviewed = [try Workspace.key(1)]
        let files = try await loaded(workspace)
        #expect(workspace.asked == [.sinceReview] && files.isSince)
        files.toggleScope()
        await files.loading?.value
        #expect(workspace.asked == [.sinceReview, .all] && !files.isSince)
        workspace.page.open(try Workspace.key(2))
        await files.loading?.value
        #expect(workspace.asked.last == .all && !files.canChoose)
    }

    @Test func aVersionThatIsGoneTurnsTheChoiceOff() async throws {
        let workspace = try Workspace()
        workspace.reviewed = [try Workspace.key(1)]
        let compare = workspace.links.compare
        workspace.links.compare = { now, scope in
            var comparison = try await compare(now, scope)
            if scope == .sinceReview { comparison.says = .versionGone }
            return comparison
        }
        let files = try await loaded(workspace)
        #expect(!files.isSince && files.canChoose && !files.canCompareWithReview)
        expectEqual(files.whyAll?.hasSuffix("Showing all changes."), true)
        files.toggleScope()
        expectEqual(workspace.asked, [.sinceReview])
    }

    // A file Git was too slow for doesn't stop an approval, but it's named until its lines are
    // here, also when it's still too slow once you open it. Any other file that can't be loaded
    // does.
    @Test func aSlowFileIsNamedForAnApproval() async throws {
        let workspace = try Workspace()
        workspace.unread = [path(1)]
        workspace.unloadable = [path(0), path(1)]
        let files = try await loaded(workspace)
        files.heard(.drawn(comparison: files.comparisonID))
        expectEqual(files.comparisonShown?.notRead, [path(1)])
        for number in [1, 0] {
            files.heard(.needs(path: path(number)))
            await files.diffs[path(number)]?.value
            expectEqual(files.comparisonShown?.notRead, (number == 1 ? [path(1)] : nil))
        }
        workspace.unloadable = []
        for number in [1, 0] {
            files.heard(.needs(path: path(number)))
            await files.diffs[path(number)]?.value
        }
        expectEqual(files.comparisonShown?.notRead, [])
    }

    @Test func theOneBeforeStaysWhenAnotherCannotBeLoaded() async throws {
        let workspace = try Workspace()
        workspace.reviewed = [try Workspace.key(1)]
        let files = try await loaded(workspace)
        files.heard(.drawn(comparison: files.comparisonID))
        let id = files.comparisonID
        workspace.links.compare = { _, _ in throw Workspace.NotThere() }
        files.load(.all)
        await files.loading?.value
        #expect(files.couldntChange && !files.isLoading && files.changes == .shown)
        #expect(files.comparisonID == id && files.isSince && files.comparisonShown != nil)
    }

    // What you opened and where you are stays, except in the file that's another one now.
    @Test func anotherComparisonLeavesTheSameFilesAlone() async throws {
        let files = try await loaded(Workspace())
        for number in 0...1 { files.heard(.open(path: path(number), lines: 5..<9)) }
        files.fold(path(2))
        files.go(to: path(2))
        files.show(try pushed(1))
        expectEqual(files.shown.map(\.opened), [[5..<9], [], []])
        #expect(files.shown[2].folded && files.current == path(2))
        #expect(files.comparisonShown == nil)
    }

    @Test func aGeneratedFileStartsFolded() async throws {
        let files = try await loaded(Workspace())
        var next = try pushed(0)
        next.files[0].generated = "Lockfile"
        files.show(next)
        expectEqual(files.shown.map(\.path), [path(1), path(2), path(0)])
        expectEqual(files.shown.map(\.folded), [false, false, true])
        expectEqual(FilesText.remaining(files.rows.toView), "3 files remaining, 1 generated")
        // With nothing else in it, that's what you came for.
        for index in next.files.indices { next.files[index].generated = "Lockfile" }
        let alone = try await loaded(Workspace())
        alone.show(next)
        #expect(!alone.shown[0].folded)
    }

    @Test func yourChoicesAreKept() async throws {
        let workspace = try Workspace()
        let files = try await loaded(workspace)
        files.choices.sideBySide = true
        workspace.page.zoom(.zoomIn)
        #expect(workspace.kept.last?.sideBySide == true && workspace.kept.last?.codeSize == 13)
    }

    // MARK: - Find

    @Test func findGoesRoundTheFilesThatShow() async throws {
        let workspace = try Workspace()
        workspace.matches = [match(0, 7), match(0, 90), match(2, 4)]
        let files = try await loaded(workspace)
        files.openFind()
        files.search("let")
        expectEqual(files.find?.isSearching, true)
        // Return doesn't wait for the timer.
        files.nextMatch(1)
        await files.searching?.value
        await files.diffs[path(0)]?.value
        #expect(files.find?.at == 0 && files.find.map(FilesText.matches) == "1 of 3")
        expectEqual(files.jump?.to, .lines(FindingPlace(path: path(0), line: 7, side: .right)))
        files.nextMatch(1)
        expectEqual(files.match, match(0, 90))
        // The one you're at stays, whatever else the filter hides.
        files.filter = "file0"
        #expect(files.match == match(0, 90) && files.find?.matches.count == 2)
        files.nextMatch(1)
        expectEqual(files.match, match(0, 7))
        files.filter = "file1"
        expectEqual(files.find.map(FilesText.matches), "No matches in the files shown")
        files.closeFind()
        #expect(files.find == nil)
    }

    @Test func aMatchInAFoldedFileOpensIt() async throws {
        let workspace = try Workspace()
        workspace.matches = [match(1, 50)]
        let files = try await loaded(workspace)
        files.markViewed([path(1)])
        files.openFind()
        files.search("let")
        files.nextMatch(1)
        await files.searching?.value
        await files.diffs[path(1)]?.value
        #expect(!files.shown[1].folded && files.shown[1].opened == [47..<54])
        expectEqual(files.rows.rows[1].viewed, .yes)
        expectEqual(files.jump?.to, .lines(FindingPlace(path: path(1), line: 50, side: .right)))
    }

    @Test func aFailedSearchIsNotAnEmptyOne() async throws {
        let workspace = try Workspace()
        workspace.links.find = { _, _, _ in throw Workspace.NotThere() }
        let files = try await loaded(workspace)
        files.openFind()
        files.search("let")
        files.nextMatch(1)
        await files.searching?.value
        expectEqual(files.find.map(FilesText.matches), "Couldn\u{2019}t search")
    }

    @Test func aSearchThatIsNotCompleteSaysSo() async throws {
        let workspace = try Workspace()
        workspace.links.find = { [match = match(0, 7), path = path(0)] _, _, _ in
            FindAnswer(matches: [match], notSearched: [path])
        }
        let files = try await loaded(workspace)
        files.openFind()
        files.search("let")
        #expect(files.find.flatMap(FilesText.part) == nil)
        files.nextMatch(1)
        await files.searching?.value
        expectEqual(files.find.map(FilesText.matches), "1 of 1")
        expectEqual(
            files.find.flatMap(FilesText.part),
            "Some files couldn\u{2019}t be searched completely")
    }

    // MARK: - The words

    @Test func anEmptyPageSaysWhy() throws {
        var comparison = Workspace.comparison(
            try Workspace.facts(try Workspace.key(1)), .sinceReview, files: 0)
        func page() -> FilesText.Page {
            FilesText.empty(comparison, FileList(comparison).shown(viewed: [:]), filter: "")
        }
        comparison.says = .noChanges
        #expect(page().title == "No changes since your review" && page().way == .allChanges)
        comparison.says = .noNewCommits
        comparison.target = .renamed(from: "basket", sameDiff: true)
        #expect(page().title == "No new commits" && page().way == .reviewChanges)
        expectEqual(
            page().detail, "Target changed from basket to main. The changes are the same.")
        // Something was pushed as well, so nobody can say that.
        comparison.says = .since
        expectEqual(FilesText.target(comparison), "Target changed from basket to main.")
        comparison.says = .all
        expectEqual(page(), FilesText.Page(title: "No changes"))
    }
}
