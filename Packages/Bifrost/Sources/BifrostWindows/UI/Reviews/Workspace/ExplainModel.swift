// The card of Explain under the lines you've selected (docs/behaviour/review-window.md,
// "Explain"), apart from how it looks. There's one card at a time. Closing it or leaving the pull
// request throws it away, and nothing of it is saved.
import BifrostReviews
import BifrostSessions
import Foundation
import Observation

@MainActor
@Observable
package final class ExplainModel {
    // Whether Explain is there at all, once there's an agent on this Mac.
    nonisolated package static let isOn = true

    package enum State: Sendable, Equatable {
        // The first time in a repository: "Share this with Claude Code?", with the text.
        case asking
        case explaining
        case answer(String)
        case stopped
        case failed(String)
    }

    // Which lines were on the screen. An old line has another number in another comparison.
    package struct Seen: Sendable, Equatable {
        package var bases: FullBases
        package var scope: ReviewScope
        package var isSinceViewed: Bool
    }

    package struct Card: Sendable, Equatable {
        // Each has its own, so a tick in the one before isn't in this one.
        package let id = UUID()
        package let repo: RepoName
        package let place: FindingPlace
        package let seen: Seen
        // nil when those lines can't be sent, and then there's nothing to try again.
        package let request: ExplainRequest?
        package fileprivate(set) var state: State
        // Ticked while it asks. It only counts once you send.
        package fileprivate(set) var always = false
        package fileprivate(set) var showsText = false

        package var words: String {
            switch state {
            case .asking: "Share this with \(Attribution.provider.program)?"
            case .explaining:
                request?.lineCount == 1
                    ? "Explaining 1 line…" : "Explaining \(request?.lineCount ?? 0) lines…"
            case .answer(let text): text
            case .stopped: "Stopped"
            case .failed(let why): why
            }
        }
    }

    package private(set) var card: Card?
    @ObservationIgnored private let store: ExplainStore
    // nil with no agent on this Mac.
    @ObservationIgnored private let run: @MainActor () -> ExplainRun?
    @ObservationIgnored private let model: @MainActor () -> ModelChoice
    @ObservationIgnored private let isOn: Bool
    // The run that goes on. A test waits for it.
    @ObservationIgnored package private(set) var running: Task<Void, Never>?

    package init(
        store: ExplainStore, isOn: Bool = ExplainModel.isOn,
        run: @escaping @MainActor () -> ExplainRun?, model: @escaping @MainActor () -> ModelChoice
    ) {
        self.store = store
        self.isOn = isOn
        self.run = run
        self.model = model
    }

    // Without it there's no button.
    package var isOffered: Bool { isOn && run() != nil }

    // Nothing's sent before you've seen the text once in this repository.
    // The same lines again only bring back the card that's there, unless there's no answer to come.
    package func explain(
        _ place: FindingPlace, in diff: FileDiff, seen: Seen, repo: RepoName
    ) {
        guard isOffered else { return }
        let request: ExplainRequest
        do throws(ExplainRequest.Refusal) {
            request = try ExplainRequest(place, in: diff)
        } catch {
            close()
            card = Card(
                repo: repo, place: place, seen: seen, request: nil, state: .failed(error.message))
            return
        }
        if let card, card.repo == repo, card.request == request, card.seen == seen {
            switch card.state {
            case .asking, .explaining, .answer: return
            case .stopped, .failed: break
            }
        }
        close()
        card = Card(repo: repo, place: place, seen: seen, request: request, state: .asking)
        if store.choices.always.contains(repo) { send() }
    }

    // The answer to the question, and the other try after Stop or a failure.
    package func send() {
        guard let card, let request = card.request, let run = run() else { return }
        switch card.state {
        case .explaining, .answer: return
        case .asking, .stopped, .failed: break
        }
        // Not on another try, as you may have taken it back in Settings by then.
        if card.state == .asking, card.always { store.choices.always.insert(card.repo) }
        self.card?.state = .explaining
        let before = running
        running = Task { [model = model()] in
            // One that was just stopped has the same folder until it has gone.
            await before?.value
            if Task.isCancelled { return }
            let outcome = await run.run(
                request, model: model, refused: store.choices.refused)
            ended(outcome, isStopped: Task.isCancelled)
        }
    }

    package func tick(always: Bool) { card?.always = always }

    // What's shared.
    package func showText(_ isOn: Bool) { card?.showsText = isOn }

    package func stop() {
        guard card?.state == .explaining else { return }
        running?.cancel()
        card?.state = .stopped
    }

    package func close() {
        running?.cancel()
        card = nil
    }

    private func ended(_ outcome: ExplainOutcome, isStopped: Bool) {
        if case .notSealed(let version) = outcome { store.choices.refused = version.description }
        // The card has moved on without it.
        if isStopped { return }
        card?.state =
            switch outcome {
            case .answer(let text): .answer(text)
            case .stopped: .stopped
            case .failed(let why): .failed(why)
            case .notSealed: .failed(ExplainRun.unsafeText)
            }
    }
}
