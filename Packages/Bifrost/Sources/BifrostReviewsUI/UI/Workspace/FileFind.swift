// Find in the files of the open pull request (docs/behaviour/review-window.md, "Files"): what you
// typed, the matches in the files that show and the one you're at. The page of the files says what
// there is to search and goes to the match.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class FileFind {
    // How long find waits for the next letter.
    nonisolated package static let typingWait = Duration.milliseconds(200)

    // What there is to search now.
    struct Files {
        var pr: PRKey
        var comparison: Comparison
        // Which comparison it is. An answer about another one is dropped.
        var id: UUID
        // The files that show, each with its place in the list.
        var index: [String: Int]
        // The file you're in.
        var current: String?
    }

    // nil while no comparison is up.
    @ObservationIgnored var files: () -> Files? = { nil }
    @ObservationIgnored var goTo: (FindingPlace) -> Void = { _ in }

    // nil while find is closed.
    package private(set) var find: FilesFind?
    // Counts the times you asked for it, so its field takes the focus again.
    package private(set) var asked = 0
    // By file, as there can be very many and each change of the list puts them in order again.
    @ObservationIgnored private var found: [String: [LineMatch]] = [:]
    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let typing: TimerSlot
    // The search that runs. A test waits for it.
    @ObservationIgnored package private(set) var searching: Task<Void, Never>?

    init(links: ReviewPageLinks, clock: any Clock<Duration>) {
        self.links = links
        typing = TimerSlot(clock: clock)
    }

    package func open() {
        guard files() != nil else { return }
        if find == nil { find = FilesFind() }
        asked += 1
    }

    package func close() {
        stop()
        find = nil
        found = [:]
    }

    func stop() {
        typing.stop()
        searching?.cancel()
    }

    package func search(_ text: String) {
        guard find != nil, find?.text != text else { return }
        searching?.cancel()
        find = FilesFind(text: text, isSearching: !text.isEmpty)
        found = [:]
        if text.isEmpty {
            typing.stop()
        } else {
            typing.start(after: Self.typingWait) { [weak self] in self?.search(moves: true) }
        }
    }

    // Another comparison is up, so the same text is looked for in that one, and you stay where you
    // are.
    func searchAgain() {
        if find != nil { search(moves: false) }
    }

    // The match after or before this one, round and round. Return doesn't wait for the timer, and
    // it searches again when that didn't work.
    package func nextMatch(_ step: Int) {
        guard let find else { return }
        if typing.isRunning || find.problem != nil {
            search(moves: true)
        } else if !find.matches.isEmpty {
            let count = find.matches.count
            let at = find.at.map { ($0 + step + count) % count } ?? (step > 0 ? 0 : count - 1)
            self.find?.at = at
            goTo(Self.place(find.matches[at]))
        }
    }

    package var match: LineMatch? {
        guard let find, let at = find.at, find.matches.indices.contains(at) else { return nil }
        return find.matches[at]
    }

    private func search(moves: Bool) {
        stop()
        guard let text = find?.text, !text.isEmpty, let files = files() else { return }
        find?.isSearching = true
        searching = Task {
            var problem: String?
            var answer = FindAnswer()
            do {
                answer = try await links.find(files.pr, text, files.comparison)
            } catch {
                problem = PRFacts.reason(error) ?? "Couldn\u{2019}t search"
            }
            guard !Task.isCancelled, let now = self.files(), now.id == files.id, find?.text == text
            else { return }
            found = Dictionary(grouping: answer.matches, by: \.at.path)
            find?.isSearching = false
            find?.isPart = !answer.notSearched.isEmpty
            find?.problem = problem
            narrow()
            // The first one from the file you're in.
            guard moves, let find, !find.matches.isEmpty else { return }
            let here = now.current.flatMap { now.index[$0] } ?? 0
            let at = find.matches.firstIndex { now.index[$0.at.path] ?? 0 >= here } ?? 0
            self.find?.at = at
            goTo(Self.place(find.matches[at]))
        }
    }

    // The matches in the files that show, in the order they're drawn. The one you're at stays.
    func narrow() {
        guard find != nil, let index = files()?.index else { return }
        let here = match
        // Matches in one file are in order already.
        let seen = found.keys.filter { index[$0] != nil }
            .sorted { index[$0] ?? 0 < index[$1] ?? 0 }
        let sorted = seen.flatMap { found[$0] ?? [] }
        find?.matches = sorted
        find?.hasOthers = seen.count < found.count
        find?.at = here.flatMap { sorted.firstIndex(of: $0) }
    }

    private static func place(_ match: LineMatch) -> FindingPlace {
        FindingPlace(path: match.at.path, line: match.at.line, side: match.at.side)
    }
}
