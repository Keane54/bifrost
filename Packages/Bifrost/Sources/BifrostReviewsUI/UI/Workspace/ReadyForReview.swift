// Your draft pull request as Overview and the bar have it: who'd be asked to review it, and how far
// that is (docs/behaviour/review-window.md, "A draft pull request"). ReadyModel makes it ready, in
// a sheet of its own.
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
    // What you've pressed for is on its way, and the button says so.
    private var isReadingAgain = false
    private var isCheckingAgain = false
    @ObservationIgnored private var follow: Task<Void, Never>?
    // A test waits for them.
    @ObservationIgnored package private(set) var reading: Task<Void, Never>?
    @ObservationIgnored package private(set) var checking: Task<Void, Never>?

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
        (isReadingAgain, isCheckingAgain) = (false, false)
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

    package func readAgain() {
        guard files.pr != nil, changes != nil else { return }
        isReadingAgain = true
        read()
    }

    // An earlier answer stays up when this one fails.
    private func read() {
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
            isReadingAgain = false
            if case .failure = new, case .success? = now { return }
            now = new
        }
    }

    // What there is to press. nil: it can't be made ready here, or nobody has said so yet.
    var offer: MainAction.Ready? {
        guard isDraft, let changes, let place, let now else {
            return now == nil && look != nil ? .loading : nil
        }
        guard case .success(let draft) = now else {
            return .unread(note, isReading: isReadingAgain)
        }
        guard draft.canChange else { return nil }
        let says = [message, note].compactMap(\.self).joined(separator: "\n")
        // One was sent and may be there.
        if changes.isInDoubt(place) { return .inDoubt(says, isChecking: isCheckingAgain) }
        return .offered(says, isRunning: changes.running.contains(place))
    }

    // What the page has read, for the sheet to start with.
    var draft: DraftNow? { try? now?.get() }

    // Who'll be asked. It stays whatever a click came to.
    package var note: String? {
        guard isDraft, changes != nil, let now else { return nil }
        guard case .success(let now) = now else { return ReadyText.unread }
        return now.canChange ? ReadyText.asks(now.asked) : nil
    }

    // What became of the last click.
    package var message: String? {
        guard isDraft, let place else { return nil }
        return changes?.results[place]?.message
    }

    // It has no way to send anything, also when a poll has settled it right before the click.
    package func checkAgain() {
        guard let changes else { return }
        isCheckingAgain = true
        checking = Task {
            await changes.check()
            isCheckingAgain = false
        }
    }
}
