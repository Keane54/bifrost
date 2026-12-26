// The list as it's drawn (docs/behaviour/review-window.md, "The list"), from everything that
// decides what's in it.
import BifrostFoundation
import BifrostReviews

struct ShownQueue: Equatable {
    var all: PRQueue
    // The ones Bifrost has merged, which the list only knows with the next poll.
    var merged: Set<PRKey> = []
    // The list as it was when the pointer came over it.
    var held: PRQueue?
    var repo: RepoName?
    var onlyNew = false
    // The one that's open stays, whatever the filter says.
    var open: PRKey?
    var search = ""

    // Where each row was while the pointer's over it, and only what the search finds.
    var queue: PRQueue {
        (held.map(withoutMerged.holding) ?? withoutMerged)
            .only(repo: repo, isNew: onlyNew, keeping: open).matching(search)
    }

    private var withoutMerged: PRQueue {
        guard !merged.isEmpty else { return all }
        return PRQueue(
            all.rows.filter { $0.group == .closed || !merged.contains($0.id) },
            isPart: all.isPart)
    }
}
