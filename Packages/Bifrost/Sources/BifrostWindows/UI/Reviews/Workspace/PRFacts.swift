// What GitHub says about the open pull request (docs/behaviour/review-window.md, "What's read"):
// how it is, for Overview, Checks and the line in Files about a new commit, and what's been said in
// it. It's read when you open it and again after each look at GitHub. A read that fails leaves the
// one before up, and with none before it the views say that it couldn't be read.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class PRFacts {
    // nil: it's on its way.
    package private(set) var head: Reading<PRHead>?
    package private(set) var talk: Reading<FullPR>?
    // The last read failed, so what's up is from the one before.
    package private(set) var isHeadOld = false
    package private(set) var isTalkOld = false

    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var pr: PRKey?
    // The look at GitHub that this was last read for.
    @ObservationIgnored private var poll: Date?
    // The reads that run. A test waits for them.
    @ObservationIgnored package private(set) var headRead: Task<PRHead, any Error>?
    @ObservationIgnored package private(set) var talkRead: Task<Void, Never>?

    init(links: ReviewPageLinks, now: @escaping () -> Date) {
        self.links = links
        self.now = now
    }

    func open(_ new: PRKey) {
        stop()
        pr = new
        head = nil
        talk = nil
        isHeadOld = false
        isTalkOld = false
        poll = links.list().lastPoll
        read()
    }

    func stop() {
        headRead?.cancel()
        talkRead?.cancel()
        headRead = nil
        talkRead = nil
    }

    // Bifrost has looked at GitHub again, so this may be old as well.
    func follow() {
        guard pr != nil, let last = links.list().lastPoll, last != poll else { return }
        poll = last
        read()
    }

    // Also the Try again of both.
    package func read() {
        guard let pr else { return }
        if headRead == nil { startHead(pr) }
        if talkRead == nil { startTalk(pr) }
    }

    // What's been said, from a read that starts now. One that runs already could be from before
    // what was just changed.
    func freshTalk() async {
        guard let pr else { return }
        talkRead?.cancel()
        startTalk(pr)
        await talkRead?.value
    }

    // How the pull request is right now, for the comparison. A read that runs already will do.
    func freshHead() async throws -> PRHead {
        guard let pr else { throw CancellationError() }
        return try await (headRead ?? startHead(pr)).value
    }

    @discardableResult
    private func startHead(_ pr: PRKey) -> Task<PRHead, any Error> {
        let read = Task { [links] in
            do {
                let head = try await links.head(pr)
                try Task.checkCancellation()
                self.head = .whole(head, at: now())
                isHeadOld = false
                headRead = nil
                return head
            } catch {
                guard !Task.isCancelled else { throw error }
                headRead = nil
                isHeadOld = head?.value != nil
                if !isHeadOld { head = .unread(Self.reason(error)) }
                throw error
            }
        }
        headRead = read
        return read
    }

    private func startTalk(_ pr: PRKey) {
        talkRead = Task { [links] in
            do {
                let talk = try await links.talk(pr)
                try Task.checkCancellation()
                self.talk = talk.truncated ? .part(talk, at: now()) : .whole(talk, at: now())
                isTalkOld = false
            } catch {
                guard !Task.isCancelled else { return }
                isTalkOld = talk?.value != nil
                if !isTalkOld { talk = .unread(Self.reason(error)) }
            }
            talkRead = nil
        }
    }

    static func reason(_ error: any Error) -> String? {
        (error as? GitHubError)?.message ?? (error as? RepoError)?.message
    }
}
