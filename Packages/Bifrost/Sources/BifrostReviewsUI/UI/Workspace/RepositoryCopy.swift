// The copy of the open pull request's repository on this Mac, which its files wait for
// (docs/behaviour/review-window.md, "Files").
import BifrostFoundation
import BifrostReviews
import Observation

@MainActor
@Observable
package final class RepositoryCopy {
    // How long a pull request is open before its repository is copied. The arrow keys open each
    // one on the way, and those aren't the ones you want to read.
    static let delay = Duration.milliseconds(500)

    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var pr: PRKey?
    // Its repository is being copied to this Mac, which the comparison waits for.
    package private(set) var isCopying = false
    // It's done at once when the repository is here already, and nil after that. A test waits for
    // it.
    @ObservationIgnored package private(set) var copying: Task<Void, any Error>?

    init(links: ReviewPageLinks, clock: any Clock<Duration>) {
        self.links = links
        self.clock = clock
    }

    // Another pull request is open. A repository that isn't here yet is copied once you've stayed
    // for a moment, as that can take a while.
    func open(_ new: PRKey) {
        stop()
        pr = new
        isCopying = false
        start(new)
    }

    // The one that runs, or a new one that asks whether the repository is here.
    func task(_ pr: PRKey) -> Task<Void, any Error> { copying ?? start(pr) }

    // One that's done or failed is forgotten, as the repository can go again and Try again has to
    // start another. When you move on, one that still waits for its turn is dropped, and one that's
    // being made goes on.
    @discardableResult
    private func start(_ pr: PRKey) -> Task<Void, any Error> {
        let task = Task { [links, clock] in
            defer {
                // Another pull request has its own by now.
                if !Task.isCancelled {
                    isCopying = false
                    copying = nil
                }
            }
            if await links.hasCopy(pr) { return }
            try Task.checkCancellation()
            isCopying = true
            try await clock.sleep(for: Self.delay)
            try await links.copyRepository(pr)
            try Task.checkCancellation()
        }
        copying = task
        return task
    }

    // How far the copying is. nil while nothing is copied.
    var line: String? { isCopying ? FilesText.copying(pr.flatMap(links.copyProgress)) : nil }

    // Ends the copy itself too, and not only the wait for it.
    func cancel() {
        guard isCopying, let pr else { return }
        stop()
        isCopying = false
        links.cancelCopy(pr)
    }

    func stop() {
        copying?.cancel()
        copying = nil
    }
}
