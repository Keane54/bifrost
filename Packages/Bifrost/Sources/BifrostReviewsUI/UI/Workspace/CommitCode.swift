// The code of one commit on its page: a fix (ReviewFixes), a resolved merge (ReviewMerge) or one of
// the pull request's own (CommitSteps). It has the files as they're drawn, and loads the diff of
// each one that comes into sight.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class CommitCode {
    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let page: FilesPage

    @ObservationIgnored private var comparison: Comparison?
    package private(set) var shown: [FileShown] = []
    // Another one when the lines on the screen aren't the ones from before any more.
    package private(set) var comparisonID = UUID()
    package private(set) var unloaded: Set<String> = []
    package private(set) var jump: DiffJump?
    private var reading = ReadingState()
    // The work that runs. A test waits for it.
    @ObservationIgnored package private(set) var diffs: [String: Task<Void, Never>] = [:]

    init(links: ReviewPageLinks, files: FilesPage) {
        self.links = links
        page = files
    }

    isolated deinit { diffs.values.forEach { $0.cancel() } }

    func clear() {
        diffs.values.forEach { $0.cancel() }
        diffs = [:]
        comparison = nil
        shown = []
        unloaded = []
        jump = nil
        reading = ReadingState()
    }

    // The same lines on another head or with another message are drawn already.
    func show(_ new: Comparison) {
        let isSame = comparison?.files == new.files
        if !isSame { clear() }
        comparison = new
        if isSame { return }
        comparisonID = UUID()
        shown = FileList(new, order: page.choices.order).shown(viewed: [:]).rows.map {
            FileShown(
                path: $0.path, oldPath: $0.file.shownOldPath,
                folded: $0.added + $0.removed > FilesPage.manyLines)
        }
        reading.order = shown.map(\.path)
    }

    // The file you're reading.
    package var current: String? { reading.fileInView ?? shown.first?.path }

    package func nextFile(_ step: Int) {
        guard let here = shown.firstIndex(where: { $0.path == current }),
            shown.indices.contains(here + step)
        else { return }
        go(to: shown[here + step].path)
    }

    func go(to path: String) {
        guard shown.contains(where: { $0.path == path }) else { return }
        jump = DiffJump(to: .file(path), takesFocus: false)
        reading.went(to: path)
    }

    package func heard(_ event: DiffEvent) {
        switch event {
        case .needs(let path): loadDiff(path)
        case .open(let path, let lines): update(path) { $0.opened.append(lines) }
        case .inSight(let sight): reading.scrolled(sight)
        case .moved(let caret, let selection):
            reading.moved(caret: caret, selection: selection)
        case .pressed, .drawn: break
        }
    }

    package func file(_ path: String) -> ChangedFile? {
        comparison?.files.first { $0.path == path }
    }

    // Also the Try again of one that couldn't be loaded.
    package func fold(_ path: String) {
        update(path) { $0.folded.toggle() }
        if let file = shown.first(where: { $0.path == path }), !file.folded, file.diff == nil {
            loadDiff(path)
        }
    }

    private func update(_ path: String, _ change: (inout FileShown) -> Void) {
        if let at = shown.firstIndex(where: { $0.path == path }) { change(&shown[at]) }
    }

    private func loadDiff(_ path: String) {
        guard diffs[path] == nil, let pr = page.pr, let comparison, let file = file(path)
        else { return }
        let id = comparisonID
        diffs[path] = Task { [links] in
            let diff = try? await links.diff(pr, file, comparison)
            guard !Task.isCancelled, comparisonID == id else { return }
            diffs[path] = nil
            update(path) {
                $0.diff = diff
                if diff == nil { $0.folded = true }
            }
            if diff == nil { unloaded.insert(path) } else { unloaded.remove(path) }
        }
    }
}
