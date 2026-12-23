// The draft form of the Review panel (docs/behaviour/reviews.md, "The Review panel"): a pending
// review that an older Bifrost left on GitHub, or added to, as it is there now. This Bifrost makes
// none (user decision, 2026-12-22), and it never adds to one, edits one or submits one. The user
// finishes it on GitHub, or deletes it here with a click and a confirm.
// - The panel offers it while the PR has a mark with its ID, and no round runs or waits
//   (offeredMark). The ID doesn't prove who wrote the review: the user may have started it. So
//   nothing happens to it without the click, and the form shows all of it first.
// - The open reads the PR and the review from GitHub (DraftQueries). The delete reads both again
//   and refuses when anything differs from what the form showed (DraftEdits.refusal,
//   DraftEdits.problem), so it never takes a text the user hasn't seen here.
// - The one write goes through the guard (DraftEdits.discard). A write that GitHub can have made is
//   never sent again by itself; a poll follows it. After a delete the mark goes.
import BifrostFoundation
import BifrostSessions
import Foundation
import Observation

@MainActor
@Observable
package final class DraftFlow {
    // What the panel shows: the suggestion of the mark with its reason and the private note ("" for
    // a mark from before the notes), and the review as GitHub gave it.
    package struct Shown: Sendable, Equatable {
        package var recommendation: Recommendation
        package var why: String
        package var note: String
        package var draft: DraftRead
        package var comments: [ShownComment]
    }

    // The PR of the last open.
    package private(set) var pr: PRKey?
    // What the open showed, or nil before a good open and after a delete.
    package private(set) var shown: Shown?
    // True while the open or an action runs.
    package private(set) var busy = false

    @ObservationIgnored private var mark: RecommendationMark?
    // The number of the last open. An open that ends after a newer one changes nothing.
    @ObservationIgnored private var opens = 0
    @ObservationIgnored private let store: ReviewsStore
    @ObservationIgnored private let github: GitHubClient
    @ObservationIgnored private let viewer: @MainActor () -> String?
    @ObservationIgnored private let ended: @MainActor () -> Void
    @ObservationIgnored private let log: LogWriter

    // viewer gives the login of the last good poll. ended asks for a poll. log is the Event
    // log.
    package init(
        store: ReviewsStore, github: GitHubClient, viewer: @escaping @MainActor () -> String?,
        ended: @escaping @MainActor () -> Void = {},
        log: LogWriter = .none
    ) {
        self.store = store
        self.github = github
        self.viewer = viewer
        self.ended = ended
        self.log = log
    }

    // True while the row still offers the draft that the open showed. False before a good open,
    // and after the mark changed (an action, a round, a newer draft of Claude).
    package var isCurrent: Bool {
        guard let pr, let mark else { return false }
        return offeredMark(pr) == mark
    }

    // Read the draft of the PR from GitHub for the panel.
    package func open(_ pr: PRKey) async throws(DraftRefusal) {
        opens += 1
        let number = opens
        self.pr = pr
        shown = nil
        mark = nil
        guard store.isOpen, let viewer = viewer(), let mark = offeredMark(pr) else {
            throw .notOffered
        }
        busy = true
        defer { busy = false }
        _ = try await readFresh(pr, viewer: viewer, mark: mark)
        let draft = try await readDraft(pr, mark: mark)
        guard number == opens else { return }
        self.mark = mark
        shown = Shown(
            recommendation: mark.value, why: mark.why, note: mark.note, draft: draft,
            comments: DraftEdits.comments(draft, drafts: store.state.drafts))
    }

    // Delete the draft on GitHub, exactly as the form shows it. The mark goes.
    package func discard(click: UserClick) async throws(DraftRefusal) {
        guard !busy else { throw .busy }
        busy = true
        defer { busy = false }
        do throws(DraftRefusal) {
            try await delete(click: click)
        } catch {
            if error.mayHaveChanged { ended() }
            throw error
        }
        ended()
    }

    // MARK: - The steps

    private func delete(click: UserClick) async throws(DraftRefusal) {
        guard store.isOpen, let pr, let viewer = viewer(), let mark, offeredMark(pr) == mark,
            let shown
        else { throw .notOffered }
        let fresh = try await readFresh(pr, viewer: viewer, mark: mark)
        let draft = try await readDraft(pr, mark: mark)
        guard offeredMark(pr) == mark else { throw .gone }
        guard draft == shown.draft else { throw .edited }
        guard let write = DraftEdits.discard(fresh, pr: pr, mark: mark, click: click) else {
            throw .guardRefused
        }
        guard store.isOpen else { throw .notOffered }
        let answer: Data
        do throws(GitHubError) {
            answer = try await github.write(write)
        } catch {
            log.record(
                .notSent(.on(pr, Self.deleting), "the delete of the pending review", pr, error))
            throw DraftEdits.failure(error)
        }
        guard write.answerNode(answer)?["id"]?.string?.isEmpty == false else {
            throw .discardUnknown
        }
        log.worked(.on(pr, Self.deleting))
        self.shown = nil
        await clearMark(pr, mark)
    }

    // The mark of the PR while the row offers the draft: a mark with the ID of one, and no round of
    // the PR that runs or waits. Else nil.
    private func offeredMark(_ pr: PRKey) -> RecommendationMark? {
        let state = store.state
        guard let prState = state.prs[pr], let mark = prState.recommendation,
            mark.reviewID != nil, prState.round == nil,
            !state.queue.contains(where: { $0.pr == pr })
        else { return nil }
        return mark
    }

    // The PR as GitHub gives it now, checked for the action.
    private func readFresh(_ pr: PRKey, viewer: String, mark: RecommendationMark)
        async throws(DraftRefusal) -> FreshPR
    {
        let fresh: FreshPR
        do throws(GitHubError) {
            fresh = try await DraftQueries.fresh(pr, viewer: viewer, on: github)
        } catch {
            log.record(.notRead(pr, error))
            throw .readFailed(error)
        }
        log.worked(.reading(pr))
        if let refusal = DraftEdits.refusal(fresh, viewer: viewer, mark: mark) { throw refusal }
        return fresh
    }

    // The draft of the mark as GitHub gives it now, checked.
    private func readDraft(_ pr: PRKey, mark: RecommendationMark) async throws(DraftRefusal)
        -> DraftRead
    {
        guard let review = mark.reviewID else { throw .gone }
        let draft: DraftRead
        do throws(GitHubError) {
            draft = try await DraftQueries.draft(review, on: github)
        } catch {
            log.record(
                LogRecord(
                    .reading(pr), "Bifrost couldn't read the pending review of \(pr.text).", error))
            throw .readFailed(error)
        }
        if let problem = DraftEdits.problem(draft, mark: mark) { throw problem }
        return draft
    }

    // The draft is gone, so its mark goes too, while it's still the mark of the action. A failed
    // save leaves it, and the next poll shows the row without it. The Event log gets a line.
    private func clearMark(_ pr: PRKey, _ mark: RecommendationMark) async {
        let saved = await store.update { state in
            guard state.prs[pr]?.recommendation == mark else { return }
            state.prs[pr]?.recommendation = nil
        }
        guard !saved else { return }
        log.record(
            LogRecord(
                .on(pr, Self.deleting), .warning, fault: .bifrost,
                "The pending review of \(pr.text) is gone, but Bifrost couldn't save that.",
                next: "The next refresh puts it right."))
    }

    private static let deleting = "Deleting the pending review"
}
