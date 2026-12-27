// One commit of the pull request at a time, over Files (docs/behaviour/review-window.md, "One
// commit at a time"). It's only for reading. The comparison under it stays exactly as it was, so
// your comments, the viewed marks and an approval are never about anything but that one.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class CommitSteps {
    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let files: FilesPage
    package let code: CommitCode

    package struct ChangedPath: Sendable, Equatable, Identifiable {
        package var path: String
        package var added: Int
        package var removed: Int
        package var id: String { path }
    }

    package enum Changed: Sendable, Equatable {
        case loading
        // With the reason, when that's known.
        case failed(String?)
        // The first of them, and how many there are.
        case files([ChangedPath], all: Int)
    }

    package private(set) var open: NewCommit?
    // Its comparison is there.
    package private(set) var isShown = false
    // It couldn't be read, with the reason when that's known.
    package private(set) var problem: String??
    // You asked for something that belongs to the whole comparison.
    package private(set) var isRefused = false
    // The file you asked for in it, until its comparison is there to go to it.
    @ObservationIgnored private var wanted: String?
    // The files of the ones you've opened in Overview.
    package private(set) var changed: [CommitID: Changed] = [:]
    // How much each one changes, as far as that has been read.
    package private(set) var sizes: [CommitID: DiffStat] = [:]
    // The ones that couldn't be read. They're read again after the next look at GitHub.
    @ObservationIgnored private var unsized: [NewCommit] = []
    // The last few, for going back and forward.
    @ObservationIgnored private var kept: [(commit: CommitID, comparison: Comparison)] = []
    static let mostKept = 3
    // More rows than this only come when you ask for them, and so do their sizes.
    nonisolated package static let mostListed = 8
    // A merge can bring in thousands of files, and Files is where to look through those.
    nonisolated static let mostFiles = 50

    // The work that runs. A test waits for it.
    @ObservationIgnored package private(set) var loading: Task<Void, Never>?
    @ObservationIgnored package private(set) var sizing: Task<Void, Never>?
    @ObservationIgnored package private(set) var reading: [CommitID: Task<Void, Never>] = [:]

    init(links: ReviewPageLinks, files: FilesPage) {
        self.links = links
        self.files = files
        code = CommitCode(links: links, files: files)
    }

    isolated deinit {
        loading?.cancel()
        sizing?.cancel()
        reading.values.forEach { $0.cancel() }
    }

    package var isOpen: Bool { open != nil }
    package var list: [NewCommit] { files.newCommits?.list ?? [] }
    // Which one of them it is. A review you've just sent, or a push you've let in, makes another
    // list, and it isn't in that one.
    package var at: Int? { open.flatMap { open in list.firstIndex { $0.id == open.id } } }

    // Another pull request.
    func opened() {
        close()
        kept = []
        sizes = [:]
        unsized = []
        sizing?.cancel()
        reading.values.forEach { $0.cancel() }
        reading = [:]
        changed = [:]
    }

    package func close() {
        guard isOpen else { return }
        loading?.cancel()
        open = nil
        isShown = false
        problem = nil
        isRefused = false
        wanted = nil
        code.clear()
    }

    package func show(_ commit: NewCommit, at path: String? = nil) {
        guard commit.id != open?.id else {
            if let path { code.go(to: path) }
            return
        }
        close()
        open = commit
        wanted = path
        load()
    }

    private func show(_ new: Comparison) {
        isShown = true
        code.show(new)
        if let wanted { code.go(to: wanted) }
        wanted = nil
    }

    // The one a step takes you to. From all changes, forward is the first one.
    package func neighbour(_ step: Int) -> NewCommit? {
        let next = isOpen ? at.map { $0 + step } : step > 0 ? 0 : nil
        return next.flatMap { list.indices.contains($0) ? list[$0] : nil }
    }

    package func load() {
        guard let commit = open, let pr = files.pr else { return }
        problem = nil
        if let last = kept.first(where: { $0.commit == commit.id }) { return show(last.comparison) }
        loading = Task { [links] in
            do {
                let new = try await links.compareCommit(pr, commit)
                guard !Task.isCancelled else { return }
                keep(commit.id, new)
                show(new)
            } catch {
                if !Task.isCancelled { problem = .some(PRFacts.reason(error)) }
            }
        }
    }

    private func keep(_ commit: CommitID, _ new: Comparison) {
        kept.removeAll { $0.commit == commit }
        kept.append((commit, new))
        if kept.count > Self.mostKept { kept.removeFirst() }
    }

    // Its files for Overview, once you open it there. It's also the Try again when that failed. The
    // comparison is kept as well, so a click on one of them has the code at once.
    package func readFiles(of commit: NewCommit) {
        switch changed[commit.id] {
        case .loading, .files: return
        case .failed, nil: break
        }
        guard let pr = files.pr else { return }
        changed[commit.id] = .loading
        reading[commit.id] = Task { [links, order = files.choices.order] in
            do {
                let new = try await links.compareCommit(pr, commit)
                guard !Task.isCancelled else { return }
                keep(commit.id, new)
                let rows = FileList(new, order: order).shown(viewed: [:]).rows
                changed[commit.id] = .files(
                    rows.prefix(Self.mostFiles).map {
                        ChangedPath(path: $0.path, added: $0.added, removed: $0.removed)
                    }, all: rows.count)
            } catch {
                guard !Task.isCancelled else { return }
                changed[commit.id] = .failed(PRFacts.reason(error))
            }
            reading[commit.id] = nil
        }
    }

    package func refuse() { isRefused = true }

    // One after the other, as Git may have to fetch the files of each. Everything a merge brought
    // in is somebody else's work, so its size would only mislead.
    package func readSizes(_ commits: [NewCommit]) async {
        guard let pr = files.pr else { return }
        for commit in commits where !commit.isMerge && sizes[commit.id] == nil {
            let size = try? await links.commitSize(pr, commit)
            guard !Task.isCancelled, files.pr == pr else { return }
            if let size {
                sizes[commit.id] = size
            } else if !unsized.contains(where: { $0.id == commit.id }) {
                unsized.append(commit)
            }
        }
    }

    func tryAgain() {
        let commits = unsized
        guard !commits.isEmpty else { return }
        unsized = []
        sizing = Task { await readSizes(commits) }
    }
}
