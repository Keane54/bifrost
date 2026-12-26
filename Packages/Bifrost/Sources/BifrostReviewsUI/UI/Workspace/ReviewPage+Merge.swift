// What the page says about merging the pull request that's open, and what's next once it's merged
// (docs/behaviour/review-window.md, "Merging").
import BifrostFoundation
import BifrostReviews
import Foundation

extension ReviewPage {
    private var merger: MergeFlow? { links.merger?() }

    // How it can be merged, or nil when merging isn't what's next.
    package var mergeWay: MergeWay? {
        guard let pr, links.list().queue[pr]?.step == .merge, mergedInto == nil else { return nil }
        guard let merger, let offer = links.mergeOffer(pr)?.offer else { return .onGitHub(nil) }
        if merger.running.contains(pr) { return .here("Merging\u{2026}") }
        let result = merger.results[pr]
        // The sheet is where you look for it.
        if merger.waitsForPoll(pr) || result == .notConfirmed {
            return .here(MergeResult.notConfirmed.message)
        }
        if let head = facts.head {
            switch head.value?.hasQueue {
            case true?: return .onGitHub(MergeWords.queue(head.value?.read.baseRef ?? ""))
            case nil: return .onGitHub(MergeWords.queueUnknown)
            case false?: break
            }
        }
        if let head = result?.refusedHead, head != offer.head { return .here(nil) }
        return .here(result?.message)
    }

    // The merge you wanted didn't go, or nobody knows, and the pull request isn't ready any more,
    // so nothing else on the page would say it. It's there until you go to another one.
    var mergeRefused: OverviewPoint? {
        guard let pr, mergeWay == nil, let result = merger?.results[pr], result.base == nil
        else { return nil }
        guard result.refusedHead == nil else {
            return OverviewPoint(
                id: "not-merged", icon: .failed, name: "Not merged", text: result.message)
        }
        return OverviewPoint(id: "not-merged", icon: .merge, name: result.message)
    }

    // Whether the sheet has anything to do for a row. It asks GitHub about the queue itself, as
    // that's only known here for the one that's open.
    func canMerge(_ row: PRKey) -> Bool {
        guard let merger, merger.results[row]?.base == nil, links.mergeOffer(row) != nil,
            links.list().queue[row]?.step == .merge
        else { return false }
        if row == pr, case .onGitHub? = mergeWay { return false }
        return true
    }

    // The branch Bifrost has merged it into. The list and the page only know with the next poll.
    package var mergedInto: String? { pr.flatMap { merger?.results[$0]?.base } }

    // The ones that Bifrost has merged.
    var merged: Set<PRKey> {
        guard let merger else { return [] }
        return Set(merger.results.lazy.filter { $0.value.base != nil }.map(\.key))
    }

    // The one that came after it, or else before it, when its sheet was open.
    func rememberNext() {
        guard let pr else { return }
        afterMerge = (pr, neighbour(1) ?? neighbour(-1))
    }

    var nextAfterMerge: PRKey? {
        guard mergedInto != nil, let afterMerge, afterMerge.pr == pr else { return nil }
        return afterMerge.next
    }

    func mergedPoint(_ base: String) -> OverviewPoint {
        var point = OverviewPoint(id: "merged", icon: .passed, name: "Merged")
        point.text = "Into \(withoutHiddenCharacters(base))"
        if neighbour(1) != nil { (point.button, point.goal) = ("Next pull request", .next) }
        return point
    }
}
