// Your draft pull request in Overview, and the button that makes it ready for review
// (docs/behaviour/review-window.md, "A draft pull request"). OwnChanges does it.
import BifrostLook
import BifrostReviews
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
package final class ReadyForReview {
    // It's read again when one of these is another one.
    private struct Asked: Equatable {
        var pr: PRKey
        var poll: Date?
        var result: OwnChangeResult?
    }

    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let files: FilesPage
    @ObservationIgnored private let facts: PRFacts

    // How it is on GitHub. nil: nobody has asked, or it's on its way.
    package private(set) var now: Result<DraftNow, GitHubError>?
    @ObservationIgnored private var asked: Asked?
    @ObservationIgnored private var follow: Task<Void, Never>?
    // A test waits for them.
    @ObservationIgnored package private(set) var reading: Task<Void, Never>?
    @ObservationIgnored package private(set) var making: Task<Void, Never>?

    init(links: ReviewPageLinks, files: FilesPage, facts: PRFacts) {
        self.links = links
        self.files = files
        self.facts = facts
        let looks = Observations { [weak self] in self?.look }
        follow = Task { [weak self] in
            for await look in looks {
                guard let self, let look, look != asked else { continue }
                asked = look
                read()
            }
        }
    }

    isolated deinit {
        follow?.cancel()
        reading?.cancel()
    }

    func opened() {
        reading?.cancel()
        asked = nil
        now = nil
    }

    private var changes: OwnChanges? { links.ownChanges?() }
    private var place: OwnChanges.Place? { files.pr.map { OwnChanges.Place($0) } }
    private var isDraftInList: Bool {
        files.pr.flatMap { links.list().queue[$0]?.isDraft } ?? false
    }

    // Only your own draft needs the read, and only when it can be made ready from here.
    private var look: Asked? {
        guard let pr = files.pr, let changes, links.list().queue[pr]?.isYours == true,
            isDraft || isDraftInList
        else { return nil }
        return Asked(
            pr: pr, poll: links.list().lastPoll, result: changes.results[OwnChanges.Place(pr)])
    }

    // The read is newer than the list, which only knows with the next poll.
    package var isDraft: Bool {
        guard files.pr != nil else { return false }
        if let state = facts.head?.value?.read.state, state != .open { return false }
        if case .success(let now)? = now { return now.isDraft && now.state == .open }
        return isDraftInList || facts.head?.value?.status == .draft
    }

    // Also Try again. An earlier answer stays up when this one fails.
    package func read() {
        guard let pr = files.pr, let changes else { return }
        reading?.cancel()
        reading = Task {
            let new: Result<DraftNow, GitHubError>
            do throws(GitHubError) {
                new = .success(try await changes.draft(pr))
            } catch {
                new = .failure(error)
            }
            guard !Task.isCancelled else { return }
            if case .failure = new, case .success? = now { return }
            now = new
        }
    }

    // nil: there's no button, as it can't be made ready here or nobody has said so yet.
    package var button: String? {
        guard isDraft, changes != nil, case .success(let now)? = now, now.canChange
        else { return nil }
        return isInDoubt ? "Check again" : "Ready for review"
    }

    // One was sent and may be there, so the button only looks.
    package var isInDoubt: Bool { place.flatMap { changes?.isInDoubt($0) } ?? false }

    package var isRunning: Bool {
        place.flatMap { changes?.running.contains($0) } ?? false
    }

    // Who'll be asked, beside the button. It stays whatever a click came to, as the next one
    // carries these names.
    package var note: String? {
        guard isDraft, changes != nil, let now else { return nil }
        guard case .success(let now) = now else {
            return "Couldn\u{2019}t load who\u{2019}s asked to review"
        }
        return now.canChange ? Self.asks(now.asked) : nil
    }

    // What became of the last click.
    package var message: String? {
        guard isDraft, let place else { return nil }
        return changes?.results[place]?.message
    }

    package var couldNotRead: Bool {
        if isDraft, case .failure? = now { true } else { false }
    }

    // GitHub asks the code owners by itself at that moment, and doesn't say beforehand who they
    // are.
    static func asks(_ people: [String]?) -> String {
        guard let people else {
            return "Asks its reviewers and any code owners. GitHub didn\u{2019}t say who they are."
        }
        if people.isEmpty {
            return "No reviewers yet. GitHub asks any code owners."
        }
        let names = people.formatted(
            .list(type: .and).locale(Locale(identifier: "en_GB")))
        return "Asks \(names) to review, and any code owners"
    }

    package func make(click: UserClick) {
        guard button != nil, !isRunning, let place, let changes, case .success(let shown)? = now
        else { return }
        making = Task {
            await changes.make(.ready(asked: shown.asked), on: place.pr, click: click)
            guard files.pr == place.pr, case .asksOthers(let people)? = changes.results[place],
                case .success(var now)? = now
            else { return }
            now.asked = people
            self.now = .success(now)
        }
    }

    // It has no way to send anything, also when a poll has settled it right before the click.
    package func checkAgain() {
        guard let changes else { return }
        making = Task { await changes.check() }
    }
}

struct ReadyRow: View {
    let page: ReviewPage

    var body: some View {
        let ready = page.ready
        if ready.button != nil || ready.note != nil || ready.message != nil {
            GridRow {
                Text("").accessibilityHidden(true)
                HStack(spacing: 8) {
                    if let button = ready.button {
                        // Each has its own button, so one that says it looks can't send.
                        if ready.isInDoubt {
                            Button(button) { ready.checkAgain() }.disabled(ready.isRunning)
                        } else {
                            Button(button) { ready.make(click: UserClick()) }
                                .disabled(ready.isRunning)
                        }
                    }
                    if ready.couldNotRead { Button("Try again") { ready.read() } }
                    VStack(alignment: .leading) {
                        if let note = ready.note { Text(note) }
                        if let message = ready.message { Text(message) }
                    }
                    .foregroundStyle(ThemeTokens.textDim.color)
                }
                .controlSize(.small)
            }
        }
    }
}
