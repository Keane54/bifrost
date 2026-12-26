// The page of the resolved merge that waits for the open pull request (docs/behaviour/
// review-window.md, "A resolved merge").
// - The merge is the one of the row (MyPRRules.waitingMerge), so it goes from here and from My PRs
//   at once.
// - The page is about the one merge you opened. When that's pushed, discarded or out of date, it
//   says so, and it never turns into another one under your pointer.
// - Push merge is off while links.sendsFixes is. It only goes when all of the merge can be read
//   and GitHub's newest head is the one it was made on.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class ReviewMerge {
    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let files: FilesPage
    @ObservationIgnored private let facts: PRFacts
    package let code: CommitCode

    private var opened: WaitingMerge?
    // You've discarded it here. The page goes once the merge has.
    private var isDiscarded = false
    package private(set) var shown: MergeShown?
    private var unread: String??

    // The work that runs. A test waits for it.
    @ObservationIgnored package private(set) var loading: Task<Void, Never>?

    init(links: ReviewPageLinks, files: FilesPage, facts: PRFacts) {
        self.links = links
        self.files = files
        self.facts = facts
        code = CommitCode(links: links, files: files)
    }

    isolated deinit { loading?.cancel() }

    // The one that waits now, or nil.
    package var waiting: WaitingMerge? { files.pr.flatMap(links.merge) }

    package var isOpen: Bool { opened != nil && !(isDiscarded && open == nil) }
    // The one on the page as it waits now. nil when it has gone.
    package var open: WaitingMerge? {
        waiting.flatMap { $0.commit == opened?.commit ? $0 : nil }
    }

    package func openPage() {
        guard !isOpen, let merge = waiting else { return }
        close()
        opened = merge
        load()
    }

    package func close() {
        guard opened != nil else { return }
        loading?.cancel()
        opened = nil
        isDiscarded = false
        shown = nil
        unread = nil
        code.clear()
    }

    private func load() {
        guard let merge = opened, let pr = files.pr else { return }
        unread = nil
        loading?.cancel()
        loading = Task { [links] in
            do {
                let new = try await links.mergeShown(pr, merge)
                guard !Task.isCancelled else { return }
                shown = new
                code.show(new.comparison)
            } catch {
                if !Task.isCancelled { unread = .some(PRFacts.reason(error)) }
            }
        }
    }

    package var problem: MergePageProblem? {
        guard let merge = open else { return isOpen ? .gone : nil }
        if case .unread(let why)? = facts.head { return .notRead(why) }
        if let head = facts.head?.value?.read.head, head != merge.head { return .newCommit(head) }
        return unread.map(MergePageProblem.notRead)
    }

    package func tryAgain() {
        if case .unread? = facts.head { facts.read() }
        if shown == nil { load() }
    }

    // MARK: - What you do with it

    package var canPush: Bool {
        links.sendsFixes && open != nil && problem == nil && facts.head?.value != nil
            && shown != nil && code.unloaded.isEmpty && !isBusy
    }
    package var canDiscard: Bool { open != nil && !isBusy }
    // Something else of the agent's runs on the pull request, and the merge stays as it is then.
    private var isBusy: Bool { files.pr.map(links.isBusy) ?? false }

    // Everything else that stands before a push is in the round (ConflictRound.pushKept).
    package func push(click: UserClick) {
        guard canPush, let merge = open, let pr = files.pr else { return }
        links.run(.pushMerge(pr, merge.commit, click: click))
        close()
    }

    // The page has asked first, as the agent would have to do the work again.
    package func discard() {
        guard canDiscard, let merge = open, let pr = files.pr else { return }
        isDiscarded = true
        links.run(.discardMerge(pr, merge.commit))
    }

    package var asksAboutPushes: Bool { open != nil && links.asksAboutPushes() }
    package func answerPushes(_ yes: Bool) { links.run(.answerPushes(yes)) }
}
