// What the bar has of the page: the numbers beside its views, and what the main button is about and
// does (docs/behaviour/review-window.md, "The open pull request" and "The main button"). MainAction
// has the order of that.
import BifrostReviews
import BifrostWindows

extension ReviewPage {
    // How much there is on one of the views that you haven't dealt with, or nil for none. Checks
    // has its mark.
    func count(_ section: ReviewSection) -> Int? {
        let count =
            switch section {
            case .overview, .checks: 0
            case .feedback: openFindings + inDraft + openTalks
            case .files: filesLeft
            }
        return count > 0 ? count : nil
    }

    // Without the ones that are in your draft, as those are counted there.
    private var openFindings: Int { findings.open.count }
    private var inDraft: Int {
        guard let pr else { return 0 }
        let draft = links.saved(pr).draft
        return draft.readyCount + draft.unfinishedCount
    }
    private var openTalks: Int {
        facts.talk?.value?.threads.count {
            !$0.thread.isResolved && !$0.thread.comments.isEmpty
        } ?? 0
    }
    // Of the comparison that's up. Until there is one it's how many GitHub says there are, as long
    // as they're all still to view.
    private var filesLeft: Int {
        if let left = files.left {
            return (files.isSince ? left.sinceReview ?? left.all : left.all).remaining
        }
        guard let pr, files.viewed.isEmpty, !links.hasReview(pr) else { return 0 }
        return row?.size?.files ?? facts.head?.value?.files ?? 0
    }

    var mainAction: MainAction? { actionFacts.flatMap(MainAction.next) }

    // What's in More because the main button is about something else.
    var otherActions: [MainAction] {
        actionFacts.map { MainAction.others(than: MainAction.next($0), $0) } ?? []
    }

    private var actionFacts: MainAction.Facts? {
        guard let pr, !isUnread else { return nil }
        let saved = links.saved(pr)
        var known = MainAction.Facts()
        known.isOwn = writing.isOwn
        known.isOpen = mergedInto == nil && facts.head?.value.map { $0.read.state == .open } ?? true
        known.sending = saved.submissionCount?.text
        known.inDraft = saved.draft.readyCount
        known.submitHold = submitHold
        known.submitTip = "\(writing.submitTitle)  \(ReviewCommand.submit.keyText ?? "")"
        known.isInFiles = section == .files
        known.isRead = facts.head != nil
        known.merge = mergeWay
        if known.isOwn {
            known.ready = ready.offer
            known.hasMerge = merge.waiting != nil
            known.isMergeOpen = merge.isOpen
            known.canResolve = agentWork?.acts(.item(.resolveNow)) == true
            known.canUpdate = branchOffer == .offered
            known.updateNote = branchNote
            known.canAsk = !askOffer.people.isEmpty
        } else {
            known.hasStarted = !files.viewed.isEmpty || files.canChoose
            known.hasReview = files.canChoose
            known.isAllViewed = isAllViewed
        }
        return known
    }

    // nil while the files are on their way. Ones that can't be read, or that wait for the copy of
    // the repository, don't make you wait here.
    private var isAllViewed: Bool? {
        if let left = files.leftNow { return left.isDone }
        guard !files.copy.isCopying, row != nil else { return false }
        return switch files.changes {
        case .none, .loading: nil
        case .failed, .shown: false
        }
    }

    // It only does what's on offer now, as the button can be a moment older than what's known.
    func press(_ action: MainAction) {
        let now = [mainAction].compactMap(\.self) + otherActions
        guard now.contains(where: { $0.press == action.press && $0.isOn }) else { return }
        switch action.press {
        case .go(let goal): go(goal)
        case .agent(let action): run(action)
        case .checkAgain: ready.checkAgain()
        case .readAgain: ready.readAgain()
        }
    }
}
