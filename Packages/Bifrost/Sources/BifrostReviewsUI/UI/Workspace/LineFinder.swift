// Where your private things about lines stand in the version that's up: the agent's findings and
// your notes. After a push they're looked for by the rule of your own comments, so their lines have
// to read exactly the same. It happens by itself, as nothing about them is public.
import BifrostReviews
import Foundation
import Observation

package enum LineSpot: Sendable, Equatable {
    // About the whole pull request.
    case whole
    // Its lines are on the screen, or would be.
    case placed(FindingPlace)
    // Nobody knows yet, as there's no comparison or the lines are still looked for.
    case looking
    // Its lines read otherwise now.
    case changed
    // Nobody can tell, as the lines couldn't be read.
    case lost
}

@MainActor
@Observable
final class LineFinder {
    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let files: FilesPage
    @ObservationIgnored private let writing: ReviewWriting
    // What was found in one comparison, by ID.
    private var found: [String: LineSpot] = [:]
    private var comparison: UUID?
    @ObservationIgnored private var asked: Set<String> = []
    // The ones whose lines couldn't be read. They're asked for again after the next look at GitHub.
    @ObservationIgnored private var failed: Set<String> = []
    @ObservationIgnored private var looking: [Task<Void, Never>] = []

    init(links: ReviewPageLinks, files: FilesPage, writing: ReviewWriting) {
        self.links = links
        self.files = files
        self.writing = writing
    }

    isolated deinit { looking.forEach { $0.cancel() } }

    func reset() {
        looking.forEach { $0.cancel() }
        looking = []
        asked = []
        failed = []
        if !found.isEmpty { found = [:] }
        comparison = nil
    }

    // What the search in this comparison said.
    func spot(_ id: String) -> LineSpot {
        comparison == files.comparisonID ? found[id] ?? .looking : .looking
    }

    func tryAgain() {
        asked.subtract(failed)
        failed = []
    }

    // Looks for the ones it hasn't looked for in this comparison yet. Each file goes by itself, so
    // one that can't be read doesn't cost the others their lines.
    func find(_ all: [(id: String, anchor: Anchor)]) {
        guard files.changes == .shown, let pr = files.pr, let now = files.comparison else { return }
        if comparison != files.comparisonID {
            reset()
            comparison = files.comparisonID
        }
        let new = all.filter { !asked.contains($0.id) }
        guard !new.isEmpty else { return }
        asked.formUnion(new.map(\.id))
        let files = Dictionary(grouping: new, by: \.anchor.place.path).sorted { $0.key < $1.key }
        looking.append(
            Task { [links] in
                for (_, new) in files {
                    let to = try? await links.move(pr, new.map(\.anchor), now)
                    guard !Task.isCancelled else { return }
                    for (at, one) in new.enumerated() {
                        guard let to, to.indices.contains(at) else {
                            found[one.id] = .lost
                            failed.insert(one.id)
                            continue
                        }
                        found[one.id] = to[at].map { .placed($0.place) } ?? .changed
                    }
                }
            })
    }

    // Its card in the code: under its line, or under the file's header when that has changed.
    func card(_ id: WritingCardID, _ spot: LineSpot, path: String?) -> CardPlace? {
        guard let now = files.comparison else { return nil }
        switch spot {
        case .whole, .looking: return nil
        case .placed(let place):
            let line = LinePlace(path: place.path, side: place.side, line: place.line)
            return CardPlace(id: id.text, path: place.path, under: writing.shown(line, now))
        case .changed, .lost:
            guard let path else { return nil }
            let file =
                now.files.first { $0.path == path } ?? now.files.first { $0.oldPath == path }
            return CardPlace(id: id.text, path: file?.path ?? path, under: nil)
        }
    }
}
