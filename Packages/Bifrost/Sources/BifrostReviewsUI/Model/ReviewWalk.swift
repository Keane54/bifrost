// The way M takes through what's still open in a pull request, the conversations and the findings
// together (docs/behaviour/review-window.md, "Files"): the files from the top, and then the ones
// that only Overview has.
import BifrostReviews

struct ReviewWalk: Equatable {
    struct Stop: Equatable {
        // A conversation or a finding.
        let card: WritingCardID
        // nil: there's no line to go to, so Overview shows it.
        let line: LinePlace?
    }

    // Where M went last. The other stops of that moment say what came next once this one is dealt
    // with, and the caret says whether you've moved it since.
    struct Last: Equatable {
        let stop: Stop
        let stops: [Stop]
        let caret: LinePlace?
    }

    let stops: [Stop]
    private let files: [String: Int]

    // files: the paths in the order of the list. Stops on one line stay in the order they come in,
    // and so do the ones without a line.
    init(_ all: [Stop], files: [String]) {
        let files = Dictionary(
            files.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        self.files = files
        stops = all.enumerated().map { at, stop in
            (place: Self.place(stop.line, files) ?? (.max, 0), at: at, stop: stop)
        }.sorted { ($0.place.file, $0.place.line, $0.at) < ($1.place.file, $1.place.line, $1.at) }
            .map(\.stop)
    }

    // The next one, or the one before with -1. Past an end it goes on from the other.
    func stop(_ step: Int, from last: Last?, caret: LinePlace?) -> Stop? {
        guard let last else { return beyond(caret, step, orOn: true) }
        // A stop in Overview has no line, and in a file that's still loading the caret isn't there
        // yet. It's where it was then, and nobody moved it.
        if caret != last.stop.line, caret != last.caret { return beyond(caret, step) }
        if let at = index(of: last.stop) {
            return stops[(at + step + stops.count) % stops.count]
        }
        let left = (step > 0 ? last.stops : last.stops.reversed()).split(
            separator: last.stop, maxSplits: 1, omittingEmptySubsequences: false)
        let next = left.reversed().joined().lazy.compactMap(index).first
        return next.map { stops[$0] } ?? end(step)
    }

    private func index(of stop: Stop) -> Int? {
        stops.firstIndex { $0.card == stop.card }
    }

    private func beyond(_ caret: LinePlace?, _ step: Int, orOn: Bool = false) -> Stop? {
        guard let caret = Self.place(caret, files) else { return end(step) }
        func isBeyond(_ stop: Stop) -> Bool {
            guard let place = Self.place(stop.line, files) else { return step > 0 }
            return (orOn && place == caret) || (step > 0 ? place > caret : place < caret)
        }
        return (step > 0 ? stops.first(where: isBeyond) : stops.last(where: isBeyond)) ?? end(step)
    }

    private func end(_ step: Int) -> Stop? { step > 0 ? stops.first : stops.last }

    // An old line goes by its own number, which is close enough to where it's drawn.
    private static func place(
        _ line: LinePlace?, _ files: [String: Int]
    ) -> (file: Int, line: Int)? {
        line.flatMap { line in files[line.path].map { ($0, line.line) } }
    }
}
