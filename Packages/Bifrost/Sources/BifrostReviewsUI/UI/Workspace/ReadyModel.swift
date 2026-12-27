// What the sheet of Ready for review shows and does (docs/behaviour/review-window.md, "A draft pull
// request"), apart from how it looks. The write and what became of it are in OwnChanges.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class ReadyModel {
    // What the one button does.
    package enum Action: Sendable, Equatable {
        case make
        // One is in doubt, so this only looks for it.
        case checkAgain
        // Read who's asked again.
        case tryAgain

        package var title: String {
            switch self {
            case .make: ReadyText.make
            case .checkAgain: "Check again"
            case .tryAgain: "Try again"
            }
        }
    }

    package let pr: PRKey
    // The draft as the sheet has it. A click is for these names, so they only change while the
    // button is off.
    package private(set) var shown: DraftNow?
    private var problem: GitHubError?
    private var isReading = false
    // Asked for while one was running, which can be from before what it's asked for.
    @ObservationIgnored private var readsAgain = false
    // Looking for the one in doubt, and then reading how it is.
    private var isChecking = false
    // The result that has been read after.
    private var handled: OwnChangeResult?
    // It's done, so there's nothing left to show.
    @ObservationIgnored package var made: () -> Void = {}
    @ObservationIgnored private let changes: OwnChanges

    // known: what the page has read already, so the names are there while they're read again.
    package init(pr: PRKey, known: DraftNow?, changes: OwnChanges) {
        self.pr = pr
        shown = known
        self.changes = changes
    }

    private var place: OwnChanges.Place { OwnChanges.Place(pr) }
    package var result: OwnChangeResult? { changes.results[place] }
    package var isRunning: Bool { changes.running.contains(place) }
    private var isInDoubt: Bool { changes.isInDoubt(place) }

    // MARK: - What it shows

    // What it's doing, or what became of the last click.
    package var status: String? {
        if isRunning { return "Marking as ready\u{2026}" }
        return result?.message ?? (isReading && shown == nil ? "Loading reviewers\u{2026}" : nil)
    }

    // Why there's nothing to click, or why nobody knows.
    package var reason: String? {
        if isRunning || isInDoubt { return nil }
        if let problem { return "\(ReadyText.unread). \(problem.message)" }
        return hold == status ? nil : hold
    }

    private var hold: String? {
        guard let shown else { return nil }
        if shown.state != .open { return OwnChangeResult.notOpen(shown.state).message }
        if !shown.isDraft { return "Already ready for review" }
        return shown.canChange ? nil : OwnChangeResult.notAllowed.message
    }

    // nil: there's nothing to do here.
    package var action: Action? {
        if case .done? = result { return nil }
        if isInDoubt { return .checkAgain }
        if problem != nil { return .tryAgain }
        return hold == nil ? .make : nil
    }

    // Not before it has said who's asked. Check again and Try again become Ready for review in the
    // same place, so it's off until the sheet has read what they came to.
    package var canAct: Bool {
        guard let action, !isRunning, !isReading, !isChecking else { return false }
        return action != .make || shown != nil && result == handled
    }

    // MARK: - The reads

    // What became of an earlier one has been in Overview, so the sheet starts with how it is now.
    package func open() async {
        if !isRunning, !isInDoubt { changes.clear(place) }
        handled = result
        await read()
    }

    // The sheet closed. One that's still open stays for Overview, and so does one that's done, as
    // that's what makes the page read the draft again.
    package func closed() { changes.forget(place) }

    private func read() async {
        readsAgain = isReading
        guard !isReading else { return }
        isReading = true
        defer { isReading = false }
        repeat {
            readsAgain = false
            let new: Result<DraftNow, GitHubError>
            do throws(GitHubError) {
                new = .success(try await changes.draft(pr))
            } catch {
                new = .failure(error)
            }
            // Nothing of it shows when another one comes after it.
            if readsAgain { continue }
            switch new {
            case .success(let now): (shown, problem) = (now, nil)
            case .failure(let error): (shown, problem) = (nil, error)
            }
        } while readsAgain
    }

    // A look at GitHub settled the one in doubt, or a click did: the sheet shows how it is then.
    package func resultChanged() async {
        guard result != handled else { return }
        handled = result
        switch result {
        case .done: made()
        case .notOpen, .asksOthers, .notAllowed, .notThere: await read()
        case .switchedOff, .busy, .failed, .notConfirmed, .gone, .changed, nil: break
        }
    }

    // MARK: - The click

    // action: what the button said. When it says something else by now, the click does nothing.
    package func act(_ action: Action, click: UserClick) async {
        guard canAct, action == self.action else { return }
        switch action {
        case .tryAgain: await read()
        // It has no way to send anything.
        case .checkAgain:
            isChecking = true
            await changes.check()
            await resultChanged()
            isChecking = false
        case .make:
            guard let shown else { return }
            await changes.make(.ready(asked: shown.asked), on: pr, click: click)
            await resultChanged()
        }
    }
}
