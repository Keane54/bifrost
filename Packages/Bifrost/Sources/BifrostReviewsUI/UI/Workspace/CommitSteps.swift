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

    package private(set) var open: NewCommit?
    // Its comparison is there.
    package private(set) var isShown = false
    // It couldn't be read, with the reason when that's known.
    package private(set) var problem: String??
    // You asked for something that belongs to the whole comparison.
    package private(set) var isRefused = false
    // How much each one changes, as far as that has been read.
    package private(set) var sizes: [CommitID: DiffStat] = [:]
    // The ones that couldn't be read. They're read again after the next look at GitHub.
    @ObservationIgnored private var unsized: [NewCommit] = []
    // The last few, for going back and forward.
    @ObservationIgnored private var kept: [(commit: CommitID, comparison: Comparison)] = []
    static let mostKept = 3
    // More rows than this only come when you ask for them, and so do their sizes.
    nonisolated package static let mostListed = 8

    // The work that runs. A test waits for it.
    @ObservationIgnored package private(set) var loading: Task<Void, Never>?
    @ObservationIgnored package private(set) var sizing: Task<Void, Never>?

    init(links: ReviewPageLinks, files: FilesPage) {
        self.links = links
        self.files = files
        code = CommitCode(links: links, files: files)
    }

    isolated deinit {
        loading?.cancel()
        sizing?.cancel()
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
    }

    package func close() {
        guard isOpen else { return }
        loading?.cancel()
        open = nil
        isShown = false
        problem = nil
        isRefused = false
        code.clear()
    }

    package func show(_ commit: NewCommit) {
        guard commit.id != open?.id else { return }
        close()
        open = commit
        load()
    }

    // The one a step takes you to. From all changes, forward is the first one.
    package func neighbour(_ step: Int) -> NewCommit? {
        let next = isOpen ? at.map { $0 + step } : step > 0 ? 0 : nil
        return next.flatMap { list.indices.contains($0) ? list[$0] : nil }
    }

    package func load() {
        guard let commit = open, let pr = files.pr else { return }
        problem = nil
        if let last = kept.first(where: { $0.commit == commit.id }) {
            isShown = true
            return code.show(last.comparison)
        }
        loading = Task { [links] in
            do {
                let new = try await links.compareCommit(pr, commit)
                guard !Task.isCancelled else { return }
                kept.append((commit.id, new))
                if kept.count > Self.mostKept { kept.removeFirst() }
                isShown = true
                code.show(new)
            } catch {
                if !Task.isCancelled { problem = .some(PRFacts.reason(error)) }
            }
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
