// The files of the open pull request (docs/behaviour/review-window.md, "Files"): its comparison,
// the list you see of it, what you've viewed, and find. An answer that comes late is dropped when
// you've moved on. Marks are saved with your review of the pull request, and everything else here
// is only this window's.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class FilesPage {
    package enum Changes: Equatable {
        case none, loading, failed, shown
    }

    // A file with more changed lines than this starts folded.
    nonisolated package static let manyLines = 1500
    // How long find waits for the next letter.
    nonisolated package static let typingWait = Duration.milliseconds(200)

    @ObservationIgnored let links: ReviewPageLinks
    @ObservationIgnored private let facts: PRFacts
    // Cmd+Z takes back what you've marked.
    @ObservationIgnored package let undo = UndoManager()
    package private(set) var pr: PRKey?

    // MARK: What's up

    package private(set) var changes = Changes.none
    package private(set) var comparison: Comparison?
    // Another comparison was asked for and didn't come. The one before is still up.
    package private(set) var couldntChange = false
    // Which comparison is up, and the last one the viewer says it has drawn.
    package private(set) var comparisonID = UUID()
    private var drawnID: UUID?
    // A comparison is on its way, also while the one before is still up.
    package private(set) var isLoading = false
    // Its repository is being copied to this Mac, which the comparison waits for.
    package private(set) var isCopying = false
    // Why it couldn't be read, when that's known.
    package private(set) var problem: String?
    private var asked = ReviewScope.all
    // The pull request as it was for the comparison that's up. Another scope keeps it, so a push
    // never comes in under another name. nil: the next comparison is of what's there then.
    @ObservationIgnored package private(set) var now: PRNow?
    // Why there's nothing to compare your review with, once that's turned out.
    package private(set) var whyAll: String?

    // MARK: The list

    private var list: FileList?
    // The last comparisons, for going back to one: what each was asked for, and what came. Your
    // newest review and the account are in it, as another one of those makes another comparison.
    private struct Kept {
        struct Question: Equatable {
            var pr: PRKey
            var scope: ReviewScope
            var review: LastReview
            var account: String?
        }
        var question: Question
        var now: PRNow
        var comparison: Comparison
    }
    static let mostKept = 5
    // The one you've seen last is at the end.
    @ObservationIgnored private var kept: [Kept] = []

    // The files since your review while all changes are up, so both numbers are known then too.
    private var since:
        (bases: FullBases, review: LastReview, list: FileList, commits: NewCommits?)?
    package private(set) var rows = FileList.Shown()
    // What the viewer draws: the rows with what's folded, opened and loaded.
    package private(set) var shown: [FileShown] = []
    @ObservationIgnored private var states: [String: FileShown] = [:]
    @ObservationIgnored private var index: [String: Int] = [:]
    @ObservationIgnored private var byPath: [String: ChangedFile] = [:]
    package private(set) var viewed: [String: ViewedMark] = [:]
    // The older marks of files that were updated before you marked them again, so taking that mark
    // away says "Updated since viewed" and not that you've never seen them.
    @ObservationIgnored private var older: [String: ViewedMark] = [:]
    // The files that show only what changed since you viewed them.
    package private(set) var sinceViewed: Set<String> = []
    // The files whose diff couldn't be loaded.
    package private(set) var unloaded: Set<String> = []
    package var filter = "" { didSet { if filter != oldValue { refresh() } } }
    package var hidesViewed = false {
        didSet {
            staying = nil
            refresh()
        }
    }
    package var choices: ReviewChoices {
        didSet {
            guard choices != oldValue else { return }
            links.keep(choices)
            guard choices.order != oldValue.order, let comparison else { return }
            list = FileList(comparison, order: choices.order)
            refresh()
        }
    }
    // The file you've marked without going on. Hide Viewed leaves it until you do.
    private var staying: String?

    // MARK: Where you are

    package private(set) var jump: DiffJump?
    package private(set) var reading = ReadingState()
    // A line to go to once its file is there.
    @ObservationIgnored private var arriving:
        (place: FindingPlace, takesFocus: Bool, card: WritingCardID?)?

    // MARK: Find

    package private(set) var find: FilesFind?
    // Counts the times you asked for it, so its field takes the focus again.
    package private(set) var findAsked = 0
    private var found = FindAnswer()
    @ObservationIgnored private let typing: TimerSlot
    @ObservationIgnored private let clock: any Clock<Duration>
    // How long a pull request is open before its repository is copied. The arrow keys open each
    // one on the way, and those aren't the ones you want to read.
    static let copyDelay = Duration.milliseconds(500)

    // The reads that run. A test waits for them.
    @ObservationIgnored package private(set) var loading: Task<Void, Never>?
    @ObservationIgnored package private(set) var copying: Task<Void, any Error>?
    @ObservationIgnored package private(set) var diffs: [String: Task<Void, Never>] = [:]
    @ObservationIgnored package private(set) var counting: Task<Void, Never>?
    @ObservationIgnored package private(set) var searching: Task<Void, Never>?

    // The first screen of the code is there.
    @ObservationIgnored var onDrawn: () -> Void = {}
    // The + or a line number was pressed, and the caret or the selection moved.
    @ObservationIgnored var onPressed: (FindingPlace) -> Void = { _ in }
    @ObservationIgnored var onMoved: () -> Void = {}

    init(links: ReviewPageLinks, facts: PRFacts, clock: any Clock<Duration>) {
        self.links = links
        self.facts = facts
        choices = links.choices()
        self.clock = clock
        typing = TimerSlot(clock: clock)
    }

    // MARK: - The pull request

    // Another pull request is open. Its files are only read once you look at them, but a repository
    // that isn't here yet is copied once you've stayed for a moment, as that can take a while.
    func open(_ new: PRKey) {
        stop()
        closeFind()
        pr = new
        changes = .none
        comparison = nil
        byPath = [:]
        now = nil
        comparisonID = UUID()
        couldntChange = false
        isLoading = false
        isCopying = false
        problem = nil
        whyAll = nil
        list = nil
        since = nil
        states = [:]
        unloaded = []
        sinceViewed = []
        older = [:]
        folders = [:]
        jump = nil
        arriving = nil
        staying = nil
        reading = ReadingState()
        viewed = links.saved(new).viewed
        asked = links.hasReview(new) ? .sinceReview : .all
        filter = ""
        undo.removeAllActions()
        refresh()
        startCopy(new)
    }

    // One that failed is forgotten, so looking at Files or Try again starts another. When you move
    // on, one that still waits for its turn is dropped, and one that's being made goes on.
    @discardableResult
    private func startCopy(_ pr: PRKey) -> Task<Void, any Error> {
        let task = Task { [links, clock] in
            if await links.hasCopy(pr) { return }
            try Task.checkCancellation()
            isCopying = true
            do {
                try await clock.sleep(for: Self.copyDelay)
                try await links.copyRepository(pr)
                try Task.checkCancellation()
                isCopying = false
            } catch {
                // Another pull request has its own by now.
                if !Task.isCancelled {
                    isCopying = false
                    copying = nil
                }
                throw error
            }
        }
        copying = task
        return task
    }

    // How far the copying is. nil while nothing is copied.
    var copyLine: String? { isCopying ? FilesText.copying(pr.flatMap(links.copyProgress)) : nil }

    // Cancel, while Files waits for the repository. Try again starts it anew.
    package func cancelCopy() {
        guard isCopying, let pr else { return }
        loading?.cancel()
        copying?.cancel()
        copying = nil
        isCopying = false
        isLoading = false
        links.cancelCopy(pr)
        guard comparison == nil else { return }
        problem = "You cancelled the copy of the repository."
        changes = .failed
    }

    func stop() {
        loading?.cancel()
        copying?.cancel()
        copying = nil
        counting?.cancel()
        searching?.cancel()
        typing.stop()
        diffs.values.forEach { $0.cancel() }
        diffs = [:]
    }

    // MARK: - The comparison

    // For a page that shows what's left to view and no code. It waits as the copying does, so the
    // arrow keys don't compare every pull request on the way.
    package func loadSoon() {
        guard changes == .none, let pr else { return }
        // There's nothing to wait for with one that's kept.
        if last(question(pr)) != nil { return load() }
        counting?.cancel()
        counting = Task { [clock] in
            try? await clock.sleep(for: Self.copyDelay)
            guard !Task.isCancelled, changes == .none else { return }
            load()
        }
    }

    private func question(_ pr: PRKey) -> Kept.Question {
        Kept.Question(
            pr: pr, scope: asked, review: links.saved(pr).reviewed, account: facts.account)
    }

    private func last(_ question: Kept.Question) -> Kept? { kept.last { $0.question == question } }

    private func keep(_ new: Kept) {
        kept.removeAll { $0.question == new.question }
        // Coming back gives the files Git was too slow for another try.
        guard new.comparison.unread.isEmpty else { return }
        kept.append(new)
        if kept.count > Self.mostKept { kept.removeFirst() }
    }

    // Reads the comparison and puts it up. It's also the Try again when that failed. One that's up
    // stays until the other is there, and so does a kept one, which is the answer when the pull
    // request is still at the same commit. latest: with what has been pushed since.
    package func load(
        _ scope: ReviewScope? = nil, latest: Bool = false, toFirstNotViewed: Bool = false
    ) {
        guard let pr else { return }
        loading?.cancel()
        asked = scope ?? asked
        if latest { self.now = nil }
        couldntChange = false
        problem = nil
        isLoading = true
        if comparison == nil { changes = .loading }
        // Taken here, so one that fails in the meantime isn't started again without you asking.
        let copying = copying ?? startCopy(pr)
        let question = question(pr)
        let last = latest || comparison != nil ? nil : last(question)
        loading = Task { [asked] in
            do {
                try await copying.value
                guard !Task.isCancelled, self.pr == pr else { return }
                if let last {
                    self.now = last.now
                    show(last.comparison)
                    if toFirstNotViewed, let next = rows.next(after: nil) { go(to: next) }
                }
                var known = self.now
                if let last {
                    let head = try await facts.recentHead().read
                    let isSame = head.head == last.now.head && head.baseRef == last.now.target
                    guard !Task.isCancelled, self.pr == pr else { return }
                    if isSame {
                        keep(last)
                        isLoading = false
                        return
                    }
                    known = nil
                }
                let now =
                    if let known { known } else {
                        try await links.now(
                            pr, latest ? facts.freshHead() : facts.recentHead())
                    }
                let comparison = try await links.compare(now, asked)
                guard !Task.isCancelled, self.pr == pr else { return }
                self.now = now
                isLoading = false
                keep(Kept(question: question, now: now, comparison: comparison))
                show(comparison)
                if toFirstNotViewed, last == nil, let next = rows.next(after: nil) { go(to: next) }
            } catch {
                guard !Task.isCancelled, self.pr == pr else { return }
                isLoading = false
                problem = PRFacts.reason(error)
                if comparison == nil { changes = .failed } else { couldntChange = true }
            }
        }
    }

    // Puts up a comparison. It has an ID of its own, so a drawing of the one before can't stand for
    // it. A file that's the same in both stays as you left it, and so does the one you're in.
    package func show(_ new: Comparison) {
        let before = comparison
        let was = Dictionary(
            (before?.files ?? []).map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        diffs.values.forEach { $0.cancel() }
        diffs = [:]
        arriving = nil
        let failed = unloaded
        unloaded = []
        let only = sinceViewed
        sinceViewed = []
        comparison = new
        byPath = Dictionary(new.files.map { ($0.path, $0) }, uniquingKeysWith: { one, _ in one })
        comparisonID = UUID()
        if asked == .sinceReview { whyAll = FilesText.whyAll(new.says) }
        let list = FileList(new, order: choices.order)
        self.list = list
        let all = list.shown(viewed: viewed).rows
        let isAllGenerated = all.allSatisfy { $0.part == .generated }
        var next: [String: FileShown] = [:]
        for row in all {
            var file = FileShown(path: row.path, oldPath: row.file.shownOldPath)
            if let old = states[row.path], was[row.path] == row.file, !failed.contains(row.path) {
                file.folded = old.folded
                // The gaps of the other comparison of the file are somewhere else.
                if !only.contains(row.path) { file.opened = old.opened }
            } else {
                file.folded =
                    !row.counts || row.viewed == .yes || row.added + row.removed > Self.manyLines
                    || row.part == .generated && !isAllGenerated
            }
            next[row.path] = file
        }
        states = next
        let here = reading.fileInView
        // With another head the caret's line can be another one. The viewer keeps you where you
        // were, and says where that is once the lines are there.
        if before?.bases.head != new.bases.head { reading = ReadingState(order: reading.order) }
        if let here { reading.went(to: here) }
        changes = .shown
        refresh()
        if find != nil { search(moves: false) }
        countSince(new, list)
    }

    // The comparison since your review has the files of both numbers. All changes has only its own,
    // so the other one is read behind it, once for each version.
    private func countSince(_ new: Comparison, _ list: FileList) {
        guard let pr, let now else { return }
        let review = links.saved(pr).reviewed
        if Self.isSince(new) {
            since = (new.bases, review, list, new.commits)
        } else if canCompareWithReview, since?.bases != new.bases || since?.review != review {
            counting?.cancel()
            counting = Task { [links] in
                let answer = try? await links.compare(now, .sinceReview)
                guard !Task.isCancelled, self.pr == pr, let answer, Self.isSince(answer)
                else { return }
                since = (answer.bases, review, FileList(answer), answer.commits)
            }
        }
    }

    // Every file of the comparison that's up, whatever the filter and Hide Viewed leave out.
    package var allRows: [FileList.Row] {
        guard changes == .shown else { return [] }
        // The list itself isn't followed, and this changes whenever it does.
        guard rows.rows.count < rows.total else { return rows.rows }
        return list?.shown(viewed: viewed).rows ?? []
    }

    // What's still to view, for every place that says so. nil until the comparison is here.
    package var left: FilesLeft? {
        guard changes == .shown, let pr, let comparison else { return nil }
        var left = FilesLeft(all: rows.allToView)
        // One from before your newest review would count what you've just reviewed.
        if let since, since.bases == comparison.bases, since.review == links.saved(pr).reviewed {
            left.sinceReview = since.list.shown(viewed: viewed).toView
        }
        return left
    }
    // What was pushed after your review. nil: nothing, or it isn't known yet.
    package var newCommits: NewCommits? {
        guard changes == .shown, let pr, let comparison else { return nil }
        if comparison.says == .versionGone { return comparison.commits }
        guard let since, since.bases == comparison.bases,
            since.review == links.saved(pr).reviewed
        else { return nil }
        return since.commits
    }
    // How much they change together, without what came in from the target.
    package var newSize: DiffStat? {
        guard newCommits != nil, let since, since.bases == comparison?.bases else { return nil }
        let rows = since.list.shown(viewed: [:]).rows.filter(\.counts)
        return DiffStat(
            files: rows.count, added: rows.reduce(0) { $0 + $1.added },
            removed: rows.reduce(0) { $0 + $1.removed })
    }
    package var leftLines: [FilesText.Left] { FilesText.left(left, hasReviewed: canChoose) }
    // The number of the comparison you're reading, which is the one every page shows.
    package var leftNow: FilesText.Left? {
        let lines = leftLines
        return lines.first { $0.scope == (isSince ? .sinceReview : .all) } ?? lines.first
    }
    // How much of that comparison you've viewed, from 0 to 1.
    package var shareViewed: Double {
        guard let left, left.all.total > 0 else { return 0 }
        let count = isSince ? left.sinceReview ?? left.all : left.all
        return count.total == 0 ? 1 : 1 - Double(count.remaining) / Double(count.total)
    }
    // Both numbers, for the tip on it.
    package var leftTip: String { leftLines.map(\.whole).joined(separator: "\n") }

    // What an approval needs: the comparison that's up now has been on the screen, and all of it
    // could be loaded. A drawing of an earlier one counts for nothing. The files Git was too slow
    // for are only named, also when one is still too slow after you've opened it.
    package var comparisonShown: ComparisonShown? {
        // The array is what a view follows, and the states have the hidden files as well.
        _ = shown
        guard changes == .shown, let comparison, drawnID == comparisonID,
            unloaded.isSubset(of: comparison.unread)
        else { return nil }
        let opened = states.values.filter { $0.diff != nil }.map(\.path)
        return ComparisonShown(comparison, opened: Set(opened))
    }

    // The pull request has gone on since the comparison that's up was made. It stays up, and the
    // window says so.
    package var news: FilesText.News? {
        guard changes == .shown, let bases = comparison?.bases, let head = facts.head?.value?.read
        else { return nil }
        let isElsewhere = !head.baseRef.isEmpty && head.baseRef != bases.base.branch
        let news = FilesText.News(
            commit: head.head == bases.head ? nil : head.head.short,
            target: isElsewhere ? .init(from: bases.base.branch, to: head.baseRef) : nil)
        return news.commit == nil && news.target == nil ? nil : news
    }

    // The scopes to choose from, with one of them off once there's nothing to compare with.
    package var canChoose: Bool { pr.map(links.hasReview) ?? false }
    package var canCompareWithReview: Bool { canChoose && whyAll == nil }
    // What's up is only what came since your review. One that couldn't be compared shows it all.
    package var isSince: Bool {
        comparison.map(Self.isSince) ?? false
    }
    private static func isSince(_ comparison: Comparison) -> Bool {
        comparison.scope == .sinceReview && FilesText.whyAll(comparison.says) == nil
    }

    // The two versions that are compared: "a07c3e2 \u{2192} e3b7714".
    package var commits: String? {
        guard let comparison, let pr else { return nil }
        var from = comparison.bases.base.branch
        if isSince {
            guard case .known(let review) = links.saved(pr).reviewed else { return nil }
            from = review.commit.short
        }
        return "\(from) \u{2192} \(comparison.bases.head.short)"
    }

    package func showSinceReview() {
        if !isSince, canCompareWithReview { load(.sinceReview) }
    }

    package func toggleScope() {
        if isSince {
            load(.all)
        } else if canCompareWithReview {
            load(.sinceReview)
        }
    }

    // MARK: - The list

    private func refresh() {
        guard let list else {
            rows = FileList.Shown()
            shown = []
            index = [:]
            return
        }
        let wasEmpty = shown.isEmpty
        rows = list.shown(
            viewed: viewed, filter: filter, hidesViewed: hidesViewed, staying: staying)
        shown = rows.rows.map { states[$0.path] ?? FileShown(path: $0.path) }
        index = Dictionary(
            shown.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { first, _ in first })
        let before = reading.order
        reading.order = shown.map(\.path)
        // The file you were in is hidden now, and no key may act on that one. The next one takes
        // its place.
        if let here = reading.fileInView, index[here] == nil {
            let at = before.firstIndex(of: here) ?? 0
            let next = before.dropFirst(at).first { index[$0] != nil }
            if let near = next ?? shown.last?.path { goThere(near) }
        } else if wasEmpty {
            // The code view is a new one, and it'd do the last jump again.
            stay()
        }
        narrow()
    }

    // The view stays at the file you're in when the ones around it change.
    private func stay() {
        if let here = reading.fileInView, index[here] != nil { goThere(here) }
    }

    package func file(_ path: String) -> FileShown? {
        // The array is what a view follows.
        let shown = shown
        return index[path].map { shown[$0] }
    }

    // The diff of the whole pull request in this file, while that's what's up.
    package func wholeDiff(_ path: String) -> FileDiff? {
        // The array is what a view follows.
        _ = shown
        guard comparison?.scope == .all, !sinceViewed.contains(path) else { return nil }
        return states[path]?.diff
    }

    package func row(_ path: String) -> FileList.Row? {
        let rows = rows.rows
        return index[path].map { rows[$0] }
    }

    private func update(_ path: String, _ change: (inout FileShown) -> Void) {
        guard var file = states[path] else { return }
        change(&file)
        states[path] = file
        if let at = index[path] { shown[at] = file }
    }

    // The folders of the list you've folded or opened yourself, by the ID of their row.
    package var folders: [String: Bool] = [:]

    package var hidesSome: Bool { rows.rows.count < rows.total }

    package func showAll() {
        hidesViewed = false
        filter = ""
    }

    package func fold(_ path: String) {
        update(path) { $0.folded.toggle() }
        // The viewer asks only once for each file, and this one may have lost its lines since.
        if let file = states[path], !file.folded, file.diff == nil { loadDiff(path) }
    }

    // MARK: - Viewed

    // The file that a key acts on: the marked one in the list, and only one that shows.
    package var current: String? {
        reading.fileInView.flatMap { index[$0] == nil ? nil : $0 } ?? shown.first?.path
    }

    // Nobody has seen a file that couldn't be loaded, nor one git was too slow for until it's here.
    package func canMark(_ path: String) -> Bool {
        let isLeft = comparison?.unread.contains(path) == true && states[path]?.diff == nil
        return !unloaded.contains(path) && !isLeft
    }

    // One you haven't viewed, and not only the one you're in.
    package var hasNext: Bool { rows.next(after: current) != nil }

    // The next one you haven't viewed, and after the last file from the top again.
    package func goToNext() {
        if let next = rows.next(after: current) { go(to: next) }
    }

    // V: marks the file you're in and goes to the next one you haven't viewed.
    package func markAndGoOn() {
        guard let path = current, let row = row(path) else { return }
        let next = rows.next(after: path)
        staying = next == nil ? path : nil
        if row.counts, row.viewed != .yes, canMark(path) { set([path: row.file.mark]) }
        go(to: next ?? path)
    }

    // Marks it, or takes the mark away. Only Shift+V goes to the file, as its header can be out of
    // sight. From the list or the box in the header, the code stays where it is.
    package func toggleViewed(_ path: String, goes: Bool = false) {
        guard let row = row(path), row.counts else { return }
        if row.viewed == .yes || canMark(path) {
            staying = path
            let mark = row.file.mark
            set([path: row.viewed == .yes ? older[path].flatMap { $0 == mark ? nil : $0 } : mark])
        }
        if goes { go(to: path) }
    }

    // Marks every one of these that shows.
    package func markViewed(_ paths: [String]) {
        let open = paths.compactMap(row).filter {
            $0.counts && $0.viewed != .yes && canMark($0.path)
        }
        guard !open.isEmpty else { return }
        let here = reading.fileInView
        set(
            Dictionary(
                open.map { ($0.path, $0.file.mark) }, uniquingKeysWith: { first, _ in first }
            ))
        // Yours has folded away under you.
        if open.contains(where: { $0.path == here }) { stay() }
    }

    // The files in this one's folder that show.
    package func folder(of path: String) -> [String] {
        let folder = FileName(path).folder
        return rows.rows.map(\.path).filter { FileName($0).folder == folder }
    }

    private func set(_ marks: [String: ViewedMark?]) {
        guard let pr else { return }
        let before = marks.reduce(into: [String: ViewedMark?]()) { all, mark in
            all.updateValue(viewed[mark.key], forKey: mark.key)
        }
        for (path, mark) in marks {
            guard let old = viewed[path], old != mark, let mark else { continue }
            if mark == byPath[path]?.mark { older[path] = old }
        }
        links.type(pr) { review in
            for (path, mark) in marks { review.viewed[path] = mark }
        }
        viewed = links.saved(pr).viewed
        for (path, mark) in marks {
            // What you've viewed gets out of the way, and what you haven't any more comes back.
            // An old mark that Cmd+Z brings back can be of another version.
            update(path) { $0.folded = mark != nil && mark == byPath[path]?.mark }
            if sinceViewed.contains(path) { showSinceViewed(path, false) }
        }
        undo.registerUndo(withTarget: self) { $0.set(before) }
        refresh()
    }

    // There's a smaller part of the file to look at: only what changed since you viewed it.
    package func hasUpdate(_ row: FileList.Row) -> Bool {
        if sinceViewed.contains(row.path) { return true }
        return !row.isAllNew
            && (row.viewed == .not(.changed) || row.viewed == .not(.mayHaveChanged))
    }

    // Only what changed in the file since you viewed it, or all of it again.
    package func showSinceViewed(_ path: String, _ isOn: Bool) {
        if isOn { sinceViewed.insert(path) } else { sinceViewed.remove(path) }
        diffs.removeValue(forKey: path)?.cancel()
        unloaded.remove(path)
        update(path) {
            $0.diff = nil
            $0.opened = []
        }
        if isOn { update(path) { $0.folded = false } }
        // The viewer asks only once for each file.
        if states[path]?.folded == false { loadDiff(path) }
    }

    // MARK: - Going somewhere

    package func go(to path: String) {
        if staying != nil, staying != path {
            staying = nil
            if hidesViewed { refresh() }
        }
        goThere(path)
    }

    private func goThere(_ path: String) {
        jump = DiffJump(to: .file(path), takesFocus: false)
        reading.went(to: path)
    }

    package func nextFile(_ step: Int) {
        if let next = rows.neighbour(step, of: current) { go(to: next) }
    }

    package func nextChange(_ step: Int) {
        guard let comparison else { return }
        let caret = reading.caret.flatMap { $0.path == current ? $0 : nil }
        if let place = comparison.change(
            step, from: caret, in: current, of: reading.order, loaded: { states[$0]?.diff })
        {
            go(to: place, takesFocus: true)
        }
    }

    // The caret or the selection again, after you've scrolled away from it.
    package func goToCaret() {
        guard let place = reading.wayBack, let file = states[place.path] else { return }
        if file.folded { go(to: place, takesFocus: true) } else { bringUp(place, takesFocus: true) }
    }

    // Has a line in clear sight that's drawn already, so what comes under it is there to see.
    package func bringUp(_ place: FindingPlace, takesFocus: Bool = false) {
        reading.went(to: place.path)
        jump = DiffJump(to: .lines(place), takesFocus: takesFocus)
    }

    // Goes to a line, wherever it's hidden. Its file may still have to be loaded.
    // card: what you're going to when that's something under the line. All of it is in sight then.
    package func go(to place: FindingPlace, takesFocus: Bool, card: WritingCardID? = nil) {
        // The lines of the other comparison have other numbers on the left.
        if sinceViewed.contains(place.path) { showSinceViewed(place.path, false) }
        let isOpen = states[place.path]?.opened.contains { $0.contains(place.line) } ?? false
        update(place.path) {
            $0.folded = false
            // Three lines around it, as around a change.
            if place.side == .right, !isOpen {
                $0.opened.append(max(1, place.line - 3)..<(place.line + 4))
            }
        }
        reading.went(to: place.path)
        if states[place.path]?.diff == nil {
            arriving = (place, takesFocus, card)
            jump = DiffJump(to: .file(place.path), takesFocus: takesFocus)
            loadDiff(place.path)
        } else {
            arriving = nil
            jump = DiffJump(to: .lines(place), takesFocus: takesFocus, card: card?.text)
        }
    }

    // MARK: - The diff of a file

    // The diff of a file again, after it couldn't be loaded.
    package func loadAgain(_ path: String) {
        update(path) { $0.folded = false }
        loadDiff(path)
    }

    private func loadDiff(_ path: String) {
        guard diffs[path] == nil, let pr, let comparison, let file = byPath[path]
        else { return }
        let id = comparisonID
        let mark = sinceViewed.contains(path) ? viewed[path] : nil
        diffs[path] = Task {
            let diff =
                if let mark {
                    try? await links.diffSince(pr, file, mark).diff
                } else {
                    try? await links.diff(pr, file, comparison)
                }
            guard !Task.isCancelled, comparisonID == id else { return }
            diffs[path] = nil
            update(path) {
                $0.diff = diff
                // Folded, with the reason and Try again in its header.
                if diff == nil { $0.folded = true }
            }
            if diff == nil { unloaded.insert(path) } else { unloaded.remove(path) }
            if let there = arriving, there.place.path == path {
                arriving = nil
                if diff != nil {
                    jump = DiffJump(
                        to: .lines(there.place), takesFocus: there.takesFocus,
                        card: there.card?.text)
                }
            }
        }
    }

    // MARK: - What the viewer says

    package func heard(_ event: DiffEvent) {
        switch event {
        case .inSight(let sight): reading.scrolled(sight)
        case .moved(let caret, let selection):
            reading.moved(caret: caret, selection: selection)
            onMoved()
        case .needs(let path): loadDiff(path)
        case .open(let path, let lines): update(path) { $0.opened.append(lines) }
        case .drawn(let comparison):
            guard comparison == comparisonID else { return }
            drawnID = comparison
            onDrawn()
        case .pressed(let place): onPressed(place)
        }
    }

    // MARK: - Find

    package func openFind() {
        guard changes == .shown else { return }
        if find == nil { find = FilesFind() }
        findAsked += 1
    }

    package func closeFind() {
        typing.stop()
        searching?.cancel()
        find = nil
        found = FindAnswer()
    }

    package func search(_ text: String) {
        guard find != nil, find?.text != text else { return }
        searching?.cancel()
        find = FilesFind(text: text, isSearching: !text.isEmpty)
        found = FindAnswer()
        if text.isEmpty {
            typing.stop()
        } else {
            typing.start(after: Self.typingWait) { [weak self] in self?.search(moves: true) }
        }
    }

    // The match after or before this one, round and round. Return doesn't wait for the timer.
    package func nextMatch(_ step: Int) {
        guard let find else { return }
        if typing.isRunning {
            search(moves: true)
        } else if !find.matches.isEmpty {
            let count = find.matches.count
            let at = find.at.map { ($0 + step + count) % count } ?? (step > 0 ? 0 : count - 1)
            self.find?.at = at
            go(to: Self.place(find.matches[at]), takesFocus: false)
        }
    }

    package var match: LineMatch? {
        guard let find, let at = find.at, find.matches.indices.contains(at) else { return nil }
        return find.matches[at]
    }

    private func search(moves: Bool) {
        typing.stop()
        searching?.cancel()
        guard let text = find?.text, !text.isEmpty, let pr, let comparison else { return }
        let id = comparisonID
        find?.isSearching = true
        searching = Task {
            var problem: String?
            var answer = FindAnswer()
            do {
                answer = try await links.find(pr, text, comparison)
            } catch {
                problem = PRFacts.reason(error) ?? "Couldn\u{2019}t search"
            }
            guard !Task.isCancelled, comparisonID == id, find?.text == text else { return }
            found = answer
            find?.isSearching = false
            find?.isPart = !answer.notSearched.isEmpty
            find?.problem = problem
            narrow()
            // The first one from the file you're in.
            guard moves, let find, !find.matches.isEmpty else { return }
            let here = current.flatMap { index[$0] } ?? 0
            let at = find.matches.firstIndex { index[$0.at.path] ?? 0 >= here } ?? 0
            self.find?.at = at
            go(to: Self.place(find.matches[at]), takesFocus: false)
        }
    }

    // The matches in the files that show, in the order they're drawn. The one you're at stays.
    private func narrow() {
        guard find != nil else { return }
        let here = match
        let seen = found.matches.filter { index[$0.at.path] != nil }
        // Matches in one file are in order already.
        let sorted = seen.enumerated().sorted { left, right in
            let one = index[left.element.at.path] ?? 0
            let two = index[right.element.at.path] ?? 0
            return one == two ? left.offset < right.offset : one < two
        }.map(\.element)
        find?.matches = sorted
        find?.hasOthers = seen.count < found.matches.count
        find?.at = here.flatMap { sorted.firstIndex(of: $0) }
    }

    private static func place(_ match: LineMatch) -> FindingPlace {
        FindingPlace(path: match.at.path, line: match.at.line, side: match.at.side)
    }
}
