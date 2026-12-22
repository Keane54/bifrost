// What the review window shows (docs/behaviour/review-window.md): the list, the pull request that's
// open, and its files. The page asks the services through its links and never changes GitHub. An
// answer that comes late is dropped when you've moved on, and a new list never touches the pull
// request that's open.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

package enum ReviewSection: Sendable, CaseIterable {
    case overview, files, checks

    package var title: String {
        switch self {
        case .overview: "Overview"
        case .files: "Files"
        case .checks: "Checks"
        }
    }
}

// The list as the services know it now.
package struct ReviewList: Sendable, Equatable {
    package var phase: ReviewsSnapshot.Phase
    package var queue: PRQueue
    // Why the last look at GitHub failed.
    package var problem: GitHubError?
    package var lastPoll: Date?
    package var isRefreshing: Bool
    // Who's signed in, once GitHub has said so.
    package var account: String?

    package init(
        phase: ReviewsSnapshot.Phase, queue: PRQueue = PRQueue(), problem: GitHubError? = nil,
        lastPoll: Date? = nil, isRefreshing: Bool = false, account: String? = nil
    ) {
        self.phase = phase
        self.queue = queue
        self.problem = problem
        self.lastPoll = lastPoll
        self.isRefreshing = isRefreshing
        self.account = account
    }
}

// What the page asks for. Each link does nothing by itself, so a test gives only what it needs.
@MainActor
package final class ReviewPageLinks {
    // It reads observed values, so the list follows them.
    package var list: @MainActor () -> ReviewList = { ReviewList(phase: .off) }
    package var run: @MainActor (ReviewsCommand) -> Void = { _ in }
    // You have it open now, or just left it.
    package var opened: @MainActor (PRKey) -> Void = { _ in }
    package var openOnGitHub: @MainActor (PRKey) -> Void = { _ in }
    package var openSettings: @MainActor () -> Void = {}
    package var copy: @MainActor (String) -> Void = { _ in }
    // The pull request as it is now, its comparison, and the diff of one file.
    package var now: @MainActor (PRKey) async throws -> PRNow = { _ in throw CancellationError() }
    package var compare: @MainActor (PRNow, ReviewScope) async throws -> Comparison = { _, _ in
        throw CancellationError()
    }
    package var diff: @MainActor (ChangedFile, Comparison) async throws -> FileDiff = { _, _ in
        throw CancellationError()
    }

    package init() {}
}

@MainActor
@Observable
package final class ReviewPage {
    package enum Changes: Equatable {
        case none, loading, failed, shown
    }

    // The time between two looks at the clock, for "40m ago".
    nonisolated package static let tick = Duration.seconds(30)
    nonisolated package static let codeSizes = 9.0...24.0
    nonisolated package static let usualCodeSize = 12.0

    package let links: ReviewPageLinks
    package private(set) var pr: PRKey?
    package var section = ReviewSection.overview {
        didSet { if section == .files, changes == .none { load() } }
    }
    package var search = ""
    package private(set) var codeSize = ReviewPage.usualCodeSize
    package private(set) var now: Date
    package let zone: TimeZone

    // The files of the pull request that's open.
    package private(set) var changes = Changes.none
    package private(set) var comparison: Comparison?
    package private(set) var files: [FileShown] = []
    // The files whose diff couldn't be loaded.
    package private(set) var unloaded: Set<String> = []
    package private(set) var jump: DiffJump?
    package private(set) var reading = ReadingState()
    // Which comparison is up, and the last one the viewer says it has drawn.
    package private(set) var comparisonID = UUID()
    private var drawnID: UUID?

    // The row of the open pull request when it was opened, for when it leaves the list.
    private var openedRow: PRQueueRow?
    // What Snoozed and Closed are, once you've folded or opened them.
    private var folds: [PRGroup: Bool] = [:]
    // The list as it was when the pointer came over it.
    private var held: PRQueue?

    @ObservationIgnored private let wallNow: () -> Date
    @ObservationIgnored private let timer: TimerSlot
    // The reads that run. A test waits for them.
    @ObservationIgnored package private(set) var loading: Task<Void, Never>?
    @ObservationIgnored package private(set) var diffs: [String: Task<Void, Never>] = [:]

    package init(
        links: ReviewPageLinks, clock: any Clock<Duration>, now: @escaping () -> Date,
        zone: TimeZone = .current
    ) {
        self.links = links
        wallNow = now
        self.now = now()
        self.zone = zone
        timer = TimerSlot(clock: clock)
    }

    // MARK: - The window

    package func start() {
        now = wallNow()
        timer.start(after: Self.tick) { [weak self] in self?.start() }
    }

    package func stop() {
        timer.stop()
        loading?.cancel()
        diffs.values.forEach { $0.cancel() }
        if let pr { links.opened(pr) }
    }

    // MARK: - The list

    package var list: ReviewList { links.list() }

    // The list as it's drawn: where each row was while the pointer's over it, and only what the
    // search finds.
    package var queue: PRQueue {
        let queue = links.list().queue
        return (held.map(queue.holding) ?? queue).matching(search)
    }

    // Everything the drawn list depends on, for whoever follows it.
    struct ListSeen: Sendable, Equatable {
        var list: ReviewList
        var queue: PRQueue
        var folded: Set<PRGroup>
        var pr: PRKey?
        var search: String
        var now: Date
    }

    var listSeen: ListSeen {
        ListSeen(
            list: list, queue: queue, folded: Set(PRGroup.allCases.filter(isFolded)), pr: pr,
            search: search, now: now)
    }

    package func pointer(isOverList: Bool) {
        held = isOverList ? links.list().queue : nil
    }

    // Snoozed and Closed start folded, unless the open pull request is in there. A search shows
    // what it finds.
    package func isFolded(_ group: PRGroup) -> Bool {
        guard group.startsFolded, search.isEmpty else { return false }
        return folds[group]
            ?? !(queue.groups.first { $0.id == group }?.rows.contains { $0.id == pr } ?? false)
    }

    package func fold(_ group: PRGroup) { folds[group] = !isFolded(group) }

    // The pull requests in the order they're drawn, without the folded ones.
    private var order: [PRKey] {
        queue.groups.filter { !isFolded($0.id) }.flatMap(\.rows).map(\.id)
    }

    package func neighbour(_ step: Int) -> PRKey? {
        let order = order
        guard let pr, let at = order.firstIndex(of: pr) else {
            return step > 0 ? order.first : order.last
        }
        return order.indices.contains(at + step) ? order[at + step] : nil
    }

    // MARK: - The pull request

    package var row: PRQueueRow? {
        guard let pr else { return nil }
        return links.list().queue[pr] ?? openedRow
    }

    package func open(_ new: PRKey) {
        guard new != pr else { return }
        if let pr { links.opened(pr) }
        clear()
        pr = new
        openedRow = links.list().queue[new]
        links.opened(new)
        if section == .files { load() }
    }

    private func clear() {
        loading?.cancel()
        diffs.values.forEach { $0.cancel() }
        diffs = [:]
        changes = .none
        comparison = nil
        files = []
        unloaded = []
        jump = nil
        reading = ReadingState()
        comparisonID = UUID()
    }

    // MARK: - The files

    // Reads the comparison and puts it up. It's also the Try again when that failed.
    package func load() {
        guard let pr else { return }
        clear()
        changes = .loading
        loading = Task {
            do {
                let now = try await links.now(pr)
                let comparison = try await links.compare(now, .all)
                guard !Task.isCancelled, self.pr == pr else { return }
                show(comparison)
            } catch {
                guard !Task.isCancelled, self.pr == pr else { return }
                changes = .failed
            }
        }
    }

    // Puts up another comparison of the same pull request. It has an ID of its own, so a drawing of
    // the one before can't stand for it.
    package func show(_ new: Comparison) {
        diffs.values.forEach { $0.cancel() }
        diffs = [:]
        unloaded = []
        comparison = new
        comparisonID = UUID()
        files = new.files.map { FileShown(path: $0.path) }
        reading.order = files.map(\.path)
        changes = .shown
    }

    // What an approval needs: the comparison that's up now has been on the screen, and all of it
    // could be loaded. A drawing of an earlier one counts for nothing.
    package var comparisonShown: ComparisonShown? {
        guard changes == .shown, let comparison, drawnID == comparisonID, unloaded.isEmpty
        else { return nil }
        return ComparisonShown(comparison)
    }

    package func go(to path: String) {
        jump = DiffJump(to: .file(path), takesFocus: false)
        reading.went(to: path)
    }

    package func fold(_ path: String) {
        guard let at = files.firstIndex(where: { $0.path == path }) else { return }
        files[at].folded.toggle()
    }

    // The diff of a file again, after it couldn't be loaded.
    package func loadAgain(_ path: String) {
        guard let at = files.firstIndex(where: { $0.path == path }) else { return }
        unloaded.remove(path)
        files[at].folded = false
        loadDiff(path)
    }

    private func loadDiff(_ path: String) {
        guard diffs[path] == nil, let comparison,
            let file = comparison.files.first(where: { $0.path == path })
        else { return }
        let id = comparisonID
        diffs[path] = Task {
            let diff = try? await links.diff(file, comparison)
            guard !Task.isCancelled, comparisonID == id,
                let at = files.firstIndex(where: { $0.path == path })
            else { return }
            diffs[path] = nil
            files[at].diff = diff
            if diff == nil {
                // Folded, with the reason and Try again in its header.
                files[at].folded = true
                unloaded.insert(path)
            }
        }
    }

    package func heard(_ event: DiffEvent) {
        switch event {
        case .inSight(let sight): reading.scrolled(sight)
        case .moved(let caret, let selection): reading.moved(caret: caret, selection: selection)
        case .needs(let path): loadDiff(path)
        case .open(let path, let lines):
            guard let at = files.firstIndex(where: { $0.path == path }) else { return }
            files[at].opened.append(lines)
        case .drawn(let comparison): if comparison == comparisonID { drawnID = comparison }
        // The box comes with writing.
        case .pressed: break
        }
    }

    // MARK: - The code size

    package func zoom(_ step: ZoomStep) {
        switch step {
        case .zoomIn: codeSize = min(codeSize + 1, Self.codeSizes.upperBound)
        case .zoomOut: codeSize = max(codeSize - 1, Self.codeSizes.lowerBound)
        case .reset: codeSize = Self.usualCodeSize
        }
    }
}
