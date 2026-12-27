// What the sheet of Update branch shows and does (docs/behaviour/review-window.md, "Updating the
// branch"), apart from how it looks, and what Overview and the menu say about it. When it may go
// and what became of it is all in BranchFlow.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class UpdateModel {
    // What the one button does.
    package enum Action: Sendable, Equatable {
        case update
        // One is in doubt, so this only looks for it.
        case checkAgain
        // Read the pull request again.
        case tryAgain

        package var title: String {
            switch self {
            case .update: "Update branch"
            case .checkAgain: "Check again"
            case .tryAgain: "Try again"
            }
        }
    }

    package let pr: PRKey
    // The pull request as the sheet has it. A click is for this one, so it only changes after a
    // click or its result, and never under your pointer.
    package private(set) var shown: BranchNow?
    // What comes in. nil: it's on its way.
    package private(set) var incoming: Result<IncomingCommits, GitHubError>?
    private var problem: GitHubError?
    private var isReading = false
    // Asked for while one was running, which can be from before what it's asked for.
    @ObservationIgnored private var readsAgain = false
    // Looking for the one in doubt, and then reading how it is.
    private var isChecking = false
    // Who had approved it before the update.
    private var approvers: [String] = []
    // The result that has been read after.
    private var handled: UpdateResult?
    @ObservationIgnored private let flow: BranchFlow

    package init(pr: PRKey, flow: BranchFlow) {
        self.pr = pr
        self.flow = flow
    }

    // MARK: - What it shows

    package var result: UpdateResult? { flow.results[pr] }
    package var isRunning: Bool { flow.running.contains(pr) }

    // It's done, with the commit before and after.
    package var updated: (from: CommitID, to: CommitID)? {
        if case .updated(_, let from, let to) = result { (from, to) } else { nil }
    }

    // What an update does, for as long as there's one to do.
    package var effects: [String] {
        guard updated == nil, let shown, shown.hold == nil else { return [] }
        let target = withoutHiddenCharacters(shown.target)
        let approvals =
            shown.approvers.isEmpty ? [] : ["May dismiss approvals: \(Self.names(shown.approvers))"]
        return ["Merges the latest \(target) into this branch with a merge commit"] + approvals
            + ["Checks may run again"]
    }

    // "14 commits from main", or why there's no list.
    package var incomingTitle: String? {
        guard !effects.isEmpty, let shown else { return nil }
        switch incoming {
        case nil: return "Loading commits\u{2026}"
        case .failure: return "Commits unavailable"
        case .success(let commits):
            return "\(commits.count) \(commits.count == 1 ? "commit" : "commits") from "
                + withoutHiddenCharacters(shown.target)
        }
    }

    // The newest first.
    package var commits: [IncomingCommits.Commit] {
        guard !effects.isEmpty, let all = try? incoming?.get() else { return [] }
        return all.commits.reversed()
    }

    // How many more there are than the list has.
    package var more: Int {
        max(((try? incoming?.get())?.count ?? 0) - commits.count, 0)
    }

    // What it's doing, or what became of the last click.
    package var status: String? {
        if isRunning { return "Updating\u{2026}" }
        if let result { return result.message }
        return isReading && shown == nil ? "Checking the branch\u{2026}" : nil
    }

    // Why there's nothing to update now, or why nobody knows.
    package var reason: String? {
        if isRunning || updated != nil || flow.isInDoubt(pr) { return nil }
        if let problem { return "Couldn\u{2019}t load the branch. \(problem.message)" }
        guard let hold = shown?.hold, result != .held(hold) else { return nil }
        return hold.message
    }

    // The approvals as GitHub has them after the update. It can take one away a moment later, so
    // this is read again with the next look at GitHub.
    package var approvals: [String] {
        guard updated != nil else { return [] }
        guard let shown else {
            return problem == nil ? [] : ["Couldn\u{2019}t check the approvals"]
        }
        let gone = approvers.filter { !shown.approvers.contains($0) }
        return (shown.approvers.isEmpty ? [] : ["Approved by \(Self.names(shown.approvers))"])
            + (gone.isEmpty ? [] : ["No longer approved by \(Self.names(gone))"])
    }

    // GitHub's own page of what came in.
    package var comparison: URL? {
        guard let updated else { return nil }
        return pr.webURL.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "compare/\(updated.from.hex)...\(updated.to.hex)")
    }

    // nil: there's nothing to do here.
    package var action: Action? {
        if updated != nil { return nil }
        if flow.isInDoubt(pr) { return .checkAgain }
        if problem != nil { return .tryAgain }
        return switch shown?.hold {
        case nil: .update
        case .checking: .tryAgain
        default: nil
        }
    }

    // Not before it has said what comes in, or that nobody knows. Check again becomes Update branch
    // in the same place, so it's off until the sheet has read what a check has found.
    package var canAct: Bool {
        guard let action, !isRunning, !isReading, !isChecking else { return false }
        return action != .update || shown != nil && !(result == .notThere && handled != result)
    }

    private static func names(_ logins: [String]) -> String {
        logins.map(withoutHiddenCharacters).joined(separator: ", ")
    }

    // MARK: - The reads

    // What became of an earlier one has been in Overview, so the sheet starts with how it is now.
    package func open() async {
        if !flow.isBusy(pr) { flow.clear(pr) }
        await read()
    }

    // The sheet closed. What's still open stays for Overview, and so does an update that's done, as
    // the page can still be from before it.
    package func closed() { if !flow.isBusy(pr), updated == nil { flow.clear(pr) } }

    private func read() async {
        readsAgain = isReading
        guard !isReading else { return }
        isReading = true
        defer { isReading = false }
        repeat {
            readsAgain = false
            await readOnce()
        } while readsAgain
    }

    // Nothing of it shows when another one comes after it.
    private func readOnce() async {
        let now: BranchNow
        do throws(GitHubError) {
            now = try await flow.read(pr)
        } catch {
            if !readsAgain { (shown, incoming, problem) = (nil, nil, error) }
            return
        }
        if readsAgain { return }
        (shown, incoming, problem) = (now, nil, nil)
        if now.hold != nil || updated != nil { return }
        let commits: Result<IncomingCommits, GitHubError>
        do throws(GitHubError) {
            commits = .success(try await flow.incoming(pr, from: now.target))
        } catch {
            commits = .failure(error)
        }
        if !readsAgain { incoming = commits }
    }

    // A look at GitHub settled the one in doubt, or a click did: the sheet shows how it is then.
    package func resultChanged() async {
        guard result != handled else { return }
        handled = result
        switch result {
        case .updated:
            shown = nil
            await read()
        case .held, .pushedFirst, .cannotTell, .notThere: await read()
        case .switchedOff, .failed, .notConfirmed, nil: break
        }
    }

    // Bifrost has looked at GitHub again.
    package func polled() async { if updated != nil { await read() } }

    // MARK: - The click

    // action: what the button said. When it says something else by now, the click does nothing.
    package func act(_ action: Action, click: UserClick) async {
        guard canAct, action == self.action else { return }
        switch action {
        case .tryAgain:
            flow.clear(pr)
            await read()
        // It has no way to send anything.
        case .checkAgain:
            isChecking = true
            await flow.check()
            await resultChanged()
            isChecking = false
        case .update:
            guard let shown else { return }
            approvers = shown.approvers
            handled = nil
            await flow.update(pr, shown, click: click)
            await resultChanged()
        }
    }
}

// MARK: - Overview and the menu

extension ReviewPage {
    // Whether the branch of the open pull request can be updated, as far as its last read says.
    package enum BranchOffer: Sendable, Equatable {
        case offered
        case held(UpdateHold)
        // How it is on GitHub isn't here.
        case unread
        // It's been updated, and the page still has the commit from before that.
        case updated
        case switchedOff

        package var why: String? {
            switch self {
            case .offered: nil
            case .held(let hold): hold.short
            case .unread: "not loaded"
            case .updated: "just updated"
            case .switchedOff: "off in this version"
            }
        }
    }

    // nil: nothing's open, or Bifrost isn't watching GitHub.
    package var branchOffer: BranchOffer? {
        guard let pr else { return nil }
        guard let updater = links.updater else { return .switchedOff }
        guard let flow = updater() else { return nil }
        // Its sheet is where you look for it.
        if flow.isBusy(pr) { return .offered }
        guard let head = facts.head?.value else { return .unread }
        if isFromBeforeUpdate { return .updated }
        let account = links.list().account?.lowercased()
        let hold = head.updateHold(isOwn: head.read.author.lowercased() == account)
        return hold.map(BranchOffer.held) ?? .offered
    }

    // The branch has been updated, and what the page says about it is older than that.
    package var isFromBeforeUpdate: Bool {
        guard let pr, case .updated(_, let old, _)? = links.updater?()?.results[pr] else {
            return false
        }
        return facts.head?.value?.read.head == old
    }

    // What there is to know about updating it: how the last update went, or why it can't be done
    // although the branch is behind.
    package var branchNote: String? { branchUpdate?.text ?? branchHold }

    var branchUpdate: OverviewRow.Merge.Update? {
        guard let pr, let flow = links.updater?() else { return nil }
        if flow.running.contains(pr) { return .init(.running, "Updating\u{2026}") }
        let head = facts.head?.value
        switch flow.results[pr] {
        // Only for as long as it's true: not with other commits on the branch or on its target.
        case .updated(_, _, let new)?:
            let isStillSo =
                head == nil || head?.read.head == new && head?.status != .behind
                && branchOffer != .offered
            guard isFromBeforeUpdate || isStillSo else { return nil }
            return flow.results[pr].map { .init(.passed, $0.message) }
        case let result?: return .init(.warning, result.message)
        case nil: return nil
        }
    }

    var branchHold: String? {
        guard case .held(let hold) = branchOffer, hold != .closed,
            facts.head?.value?.status == .behind
        else { return nil }
        return hold.message
    }
}
