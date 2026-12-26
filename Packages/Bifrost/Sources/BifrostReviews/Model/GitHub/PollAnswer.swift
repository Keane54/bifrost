// The answer of one poll (docs/behaviour/reviews.md, "The GitHub data"): the viewer and the four
// lists of PRs. GitHub can answer with data and errors together. The answer then keeps the data,
// and the errors go with it. Only an answer with no usable data fails.
import BifrostFoundation
import Foundation

package struct PollAnswer: Sendable, Equatable {
    // What the answer lacks, for the line at the foot of the panel until a whole one comes. A cut
    // reviewed or closed search isn't in it, as those only refresh what Bifrost keeps by itself.
    package struct Gaps: Sendable, Equatable {
        // GitHub gave errors, or a search or a PR that Bifrost couldn't read.
        package var isUnread = false
        // How many PRs of the list came when GitHub has more of them, else nil.
        package var toReview: Int?, mine: Int?

        package init(isUnread: Bool = false, toReview: Int? = nil, mine: Int? = nil) {
            self.isUnread = isUnread
            self.toReview = toReview
            self.mine = mine
        }

        // The line on the tab, or nil when nothing is missing there. What couldn't be read can be
        // of any tab.
        package func line(_ tab: ReviewsTab) -> String? {
            if isUnread { return "Some pull requests couldn't be read." }
            switch tab {
            case .toReview: return toReview.map { "Showing only \($0) of the review requests." }
            case .mine: return mine.map { "Showing only \($0) of your pull requests." }
            case .reviewed, .closed: return nil
            }
        }
    }

    package var gaps: Gaps {
        let searches: [WireFault] = [.toReview, .mine, .reviewed, .closed]
        return Gaps(
            isUnread: !errors.isEmpty || !reviewedErrors.isEmpty || dropped > 0
                || faults.contains(where: searches.contains),
            toReview: toReviewCut ? toReview.count : nil, mine: mineCut ? mine.count : nil)
    }

    package var viewer: String
    package var toReview: [PullRequest]
    package var mine: [PullRequest]
    // True when GitHub has more PRs than the first 50 of the list, or when the answer has no
    // result for the list. Either way the list can lack open PRs.
    package var toReviewCut: Bool
    package var mineCut: Bool
    // The error messages of a partial answer, each one time, 200 characters at most. A list can
    // then lack PRs that are open. An error inside the reviewed or closed search goes in
    // reviewedErrors instead, so a failing new search never makes For review and My PRs look
    // incomplete.
    package var errors: [String]
    // The count of PRs that the answer left out because they were not valid.
    package var dropped: Int
    // The fields and lists that GitHub left out or gave in a form that Bifrost can't read, each
    // one time, sorted. Each such field reads as missing, each such list as cut, and the PR
    // stays.
    package var faults: [WireFault]
    // The open and the closed PRs you've reviewed, newest update first.
    package var reviewed: [ReviewedPR]
    package var closed: [ReviewedPR]
    // True when GitHub has more, or the search is missing or unreadable. They're there for the
    // log and the tests, and no rule reads them.
    package var reviewedCut: Bool
    package var closedCut: Bool
    // The error messages whose path starts in the reviewed or closed search, kept as errors are.
    // They go to the log with the others.
    package var reviewedErrors: [String]

    // True when the PR has closed, or is in none of the lists. nil when the answer can't tell, as
    // GitHub cut a list or something in the answer failed.
    package func isGone(_ pr: PRKey) -> Bool? {
        if (toReview + mine).contains(where: { $0.key == pr }) { return false }
        if reviewed.contains(where: { $0.key == pr }) { return false }
        if closed.contains(where: { $0.key == pr }) { return true }
        let whole =
            !toReviewCut && !mineCut && !reviewedCut && errors.isEmpty && reviewedErrors.isEmpty
            && dropped == 0
        return whole ? true : nil
    }

    // The longest error message that the answer keeps.
    static let errorLimit = 200

    package init(
        viewer: String, toReview: [PullRequest] = [], mine: [PullRequest] = [],
        toReviewCut: Bool = false, mineCut: Bool = false, errors: [String] = [], dropped: Int = 0,
        faults: [WireFault] = [], reviewed: [ReviewedPR] = [], closed: [ReviewedPR] = [],
        reviewedCut: Bool = false, closedCut: Bool = false, reviewedErrors: [String] = []
    ) {
        self.viewer = viewer
        self.toReview = toReview
        self.mine = mine
        self.toReviewCut = toReviewCut
        self.mineCut = mineCut
        self.errors = errors
        self.dropped = dropped
        self.faults = faults
        self.reviewed = reviewed
        self.closed = closed
        self.reviewedCut = reviewedCut
        self.closedCut = closedCut
        self.reviewedErrors = reviewedErrors
    }

    // Reads the output of gh. The answer is usable when it names the viewer and, if it holds
    // errors, also has a result for For review and My PRs. An answer that is not JSON, or that
    // names no viewer, is a bad answer. An answer with errors and no usable data is the refusal
    // of GitHub. A missing reviewed or closed search doesn't fail the answer: that list is empty,
    // cut and has its fault, and its errors go in reviewedErrors. A closed PR that's neither
    // merged nor closed is left out with its fault, as it would read as an open one.
    package static func decode(_ data: Data) -> Result<PollAnswer, GitHubError> {
        guard let wire = try? JSONDecoder().decode(PollWire.self, from: data) else {
            return .failure(.badAnswer)
        }
        let failures = wire.errors ?? []
        let errors = messages(failures)
        let body = wire.data
        let viewer = body?.viewer?.login
        if !errors.isEmpty, viewer == nil || body?.toReview == nil || body?.mine == nil {
            return .failure(.refused(errors[0]))
        }
        guard let body, let viewer else { return .failure(.badAnswer) }
        var faults = WireFaults()
        // An error with no place can be about either of them.
        func hasErrors(_ search: String) -> Bool {
            failures.contains { $0.root == nil || $0.root == search }
        }
        let inDoubt = (toReview: hasErrors("toReview"), mine: hasErrors("mine"))
        let toReview = list(body.toReview, .toReview, &faults) {
            var pr = $0.pullRequest(viewer: viewer, isToReview: true, faults: &$1)
            if inDoubt.toReview { pr?.checks.doubt() }
            return pr
        }
        let mine = list(body.mine, .mine, &faults) {
            var pr = $0.pullRequest(viewer: viewer, isToReview: false, faults: &$1)
            if inDoubt.mine { pr?.checks.doubt() }
            return pr
        }
        let reviewed = list(body.reviewed, .reviewed, &faults) {
            $0.reviewedPR(viewer: viewer, faults: &$1)
        }
        let closed = list(body.closed, .closed, &faults) { node, faults -> ReviewedPR? in
            guard let pr = node.reviewedPR(viewer: viewer, faults: &faults) else { return nil }
            guard pr.closure != nil else {
                faults.add(.state)
                return nil
            }
            return pr
        }
        let inNewSearch = { (failure: PollWire.Failure) in
            failure.root.map(newSearches.contains) ?? false
        }
        return .success(
            PollAnswer(
                viewer: viewer, toReview: toReview.items, mine: mine.items,
                toReviewCut: body.toReview?.isCut ?? true, mineCut: body.mine?.isCut ?? true,
                errors: messages(failures.filter { !inNewSearch($0) }),
                dropped: toReview.dropped + mine.dropped + reviewed.dropped + closed.dropped,
                faults: faults.sorted, reviewed: reviewed.items, closed: closed.items,
                reviewedCut: body.reviewed?.isCut ?? true, closedCut: body.closed?.isCut ?? true,
                reviewedErrors: messages(failures.filter(inNewSearch))))
    }

    // The names of the reviewed and closed searches in the query, which start the path of an
    // error inside them.
    private static let newSearches: Set<String> = ["reviewed", "closed"]

    // The PRs of one search. A search that is missing or unread gets its fault, and a PR with no
    // valid key is dropped.
    private static func list<Item>(
        _ search: PollWire.Search?, _ fault: WireFault, _ faults: inout WireFaults,
        _ read: (PullRequestWire, inout WireFaults) -> Item?
    ) -> (items: [Item], dropped: Int) {
        if search?.unread ?? true { faults.add(fault) }
        let items = (search?.items ?? []).compactMap { item in
            item.decoded.flatMap { read($0, &faults) }
        }
        return (items, (search?.items.count ?? 0) - items.count)
    }

    // Each message one time, in the order of the answer, with no hidden characters. An error
    // with no message gives a general text.
    static func messages(_ failures: [PollWire.Failure]) -> [String] {
        var seen: [String] = []
        for failure in failures {
            let text = String(
                withoutHiddenCharacters(failure.message ?? "").trimmed().prefix(errorLimit))
            let message = text.isEmpty ? "GitHub gave an error." : text
            if !seen.contains(message) { seen.append(message) }
        }
        return seen
    }
}
