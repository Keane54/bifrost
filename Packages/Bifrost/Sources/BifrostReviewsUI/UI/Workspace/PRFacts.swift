// What GitHub says about the open pull request (docs/behaviour/review-window.md, "What's read"):
// how it is, for Overview, Checks and the line in Files about a new commit, and what's been said in
// it. It's read when you open it and again after each look at GitHub. A read that fails leaves the
// one before up, and with none before it the views say that it couldn't be read.
//
// The last read of the ones you've been in stays in memory, so going back shows it at once, and the
// one under a resting pointer is read ahead. None of that decides a write: each write reads GitHub
// itself first.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class PRFacts {
    // How many pull requests are kept, for how long a read is new enough to do without another one,
    // how long the pointer rests on a row before it's read ahead, and how many are at once.
    static let most = 20
    static let age: TimeInterval = 60
    static let rest = Duration.milliseconds(200)
    static let mostAhead = 2

    // A read that worked, and the look at GitHub it was for.
    private struct Kept<Value> {
        var reading: Reading<Value>
        var at: Date
        var poll: Date?
        // Something has been changed or gone wrong since.
        var isOld = false
    }

    private struct Entry {
        let pr: PRKey
        var head: Kept<PRHead>?
        var talk: Kept<FullPR>?
    }

    private struct Reads {
        var head: Task<PRHead, any Error>?
        var talk: Task<Void, Never>?
    }

    // nil: it's on its way.
    package private(set) var head: Reading<PRHead>?
    package private(set) var talk: Reading<FullPR>?
    // The last read failed, so what's up is from the one before.
    package private(set) var isHeadOld = false
    package private(set) var isTalkOld = false
    // What's up is from when you were here last, and the new read isn't there yet.
    private var isHeadKept = false
    private var isTalkKept = false
    // What's up is GitHub's last answer, for what an old one can't say.
    package var isHeadNew: Bool { head?.value != nil && !isHeadOld && !isHeadKept }
    package var isTalkNew: Bool { talk?.value != nil && !isTalkOld && !isTalkKept }
    // The same, and nothing was cut from it.
    var hasAllTalk: Bool {
        if case .whole? = talk { isTalkNew } else { false }
    }

    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private(set) var pr: PRKey?
    // The look at GitHub that this was last read for.
    @ObservationIgnored private var poll: Date?
    // The reads that run. A test waits for them.
    package private(set) var headRead: Task<PRHead, any Error>?
    package private(set) var talkRead: Task<Void, Never>?
    package var isReading: Bool { headRead != nil || talkRead != nil }
    // GitHub answered about the one that's open.
    @ObservationIgnored var onHead: () -> Void = {}

    // The one you were in last is at the end.
    @ObservationIgnored private var kept: [Entry] = []
    // Whose they are. Another account may not even see the same pull requests.
    @ObservationIgnored package private(set) var account: String?
    @ObservationIgnored private var ahead: [PRKey: Reads] = [:]
    // The row under the pointer, and whether it's been there for long enough.
    @ObservationIgnored private var pointed: PRKey?
    @ObservationIgnored private var hasRested = false
    @ObservationIgnored let resting: TimerSlot

    init(links: ReviewPageLinks, clock: any Clock<Duration>, now: @escaping () -> Date) {
        self.links = links
        self.now = now
        resting = TimerSlot(clock: clock)
    }

    // What's kept is up at once, and it's only read again when it isn't new enough. A read that
    // was started ahead goes on as this one's.
    func open(_ new: PRKey) {
        stopReads()
        checkAccount()
        pr = new
        poll = links.list().lastPoll
        let last = touch(new)
        head = last.head?.reading
        talk = last.talk?.reading
        isHeadOld = false
        isTalkOld = false
        isHeadKept = last.head != nil && !isFresh(last.head)
        isTalkKept = last.talk != nil && !isFresh(last.talk)
        let running = ahead.removeValue(forKey: new)
        headRead = running?.head
        talkRead = running?.talk
        if headRead == nil, !isFresh(last.head) { startHead(new) }
        if talkRead == nil, !isFresh(last.talk) { startTalk(new) }
        readAhead()
    }

    // The window closed, so nothing goes on.
    func stop() {
        stopReads()
        point(at: nil)
        for reads in ahead.values {
            reads.head?.cancel()
            reads.talk?.cancel()
        }
        ahead = [:]
    }

    private func stopReads() {
        headRead?.cancel()
        talkRead?.cancel()
        headRead = nil
        talkRead = nil
    }

    // Bifrost has looked at GitHub again, so this may be old as well.
    func follow() {
        if checkAccount(), let pr { return open(pr) }
        guard pr != nil, let last = links.list().lastPoll, last != poll else { return }
        poll = last
        let list = links.list()
        if list.phase == .on { kept.removeAll { $0.pr != pr && list.queue[$0.pr] == nil } }
        read()
    }

    // Also the Try again of both.
    package func read() {
        guard let pr else { return }
        if headRead == nil { startHead(pr) }
        if talkRead == nil { startTalk(pr) }
    }

    // What's been said, from a read that starts now. One that runs already could be from before
    // what was just changed. False when it didn't work, or when another read took its place.
    func freshTalk() async -> Bool {
        guard let pr else { return false }
        talkRead?.cancel()
        change(pr) { $0.talk?.isOld = true }
        startTalk(pr)
        guard let read = talkRead else { return false }
        await read.value
        return !read.isCancelled && self.pr == pr && isTalkNew
    }

    // How the pull request is right now, for the comparison. A read that runs already will do.
    func freshHead() async throws -> PRHead {
        guard let pr else { throw CancellationError() }
        return try await (headRead ?? startHead(pr)).value
    }

    // The same, or the one that's up while that's new enough.
    func recentHead() async throws -> PRHead {
        if headRead == nil, let last = kept.last(where: { $0.pr == pr })?.head, isFresh(last),
            let head = last.reading.value
        {
            return head
        }
        return try await freshHead()
    }

    // MARK: - What's kept

    // From the same look at GitHub as the list and less than a minute old. While Bifrost looks
    // again, as it does after each write, nothing counts as new.
    private func isFresh<Value>(_ last: Kept<Value>?) -> Bool {
        guard let last, !last.isOld else { return false }
        let list = links.list()
        let age = now().timeIntervalSince(last.at)
        return last.poll == list.lastPoll && !list.isRefreshing && age >= 0 && age < Self.age
    }

    // Both reads of it are there, for a test.
    func isKept(_ pr: PRKey) -> Bool {
        kept.contains { $0.pr == pr && $0.head != nil && $0.talk != nil }
    }

    private func change(_ pr: PRKey, _ change: (inout Entry) -> Void) {
        if let at = kept.firstIndex(where: { $0.pr == pr }) { change(&kept[at]) }
    }

    // Makes it the newest one. The oldest goes when there are too many.
    @discardableResult
    private func touch(_ pr: PRKey) -> Entry {
        let at = kept.firstIndex { $0.pr == pr }
        let entry = at.map { kept.remove(at: $0) } ?? Entry(pr: pr)
        kept.append(entry)
        if kept.count > Self.most { kept.removeFirst(kept.count - Self.most) }
        return entry
    }

    // True when somebody else has signed in, and then nothing that was read stays. The list has no
    // account while Bifrost asks who it is, which changes nothing.
    @discardableResult
    private func checkAccount() -> Bool {
        guard let new = links.list().account?.lowercased(), new != account else { return false }
        let isOther = account != nil
        account = new
        guard isOther else { return false }
        stop()
        kept = []
        return true
    }

    // MARK: - Reading ahead

    // The pointer is on this row, or on none. It only reads, so the row doesn't count as opened.
    func point(at new: PRKey?) {
        guard new != pointed else { return }
        pointed = new
        hasRested = false
        resting.stop()
        guard new != nil else { return }
        resting.start(after: Self.rest) { [weak self] in
            self?.hasRested = true
            self?.readAhead()
        }
    }

    // One that has to wait for its turn starts when another is done, if the pointer's still there.
    private func readAhead() {
        guard hasRested, let next = pointed, next != pr, ahead[next] == nil,
            ahead.count < Self.mostAhead
        else { return }
        let last = kept.last { $0.pr == next }
        let needs = (head: !isFresh(last?.head), talk: !isFresh(last?.talk))
        guard needs.head || needs.talk else { return }
        // Once is enough for as long as the pointer stays, also when it fails.
        hasRested = false
        ahead[next] = Reads()
        if needs.head { startHead(next) }
        if needs.talk { startTalk(next) }
    }

    private func ended(_ pr: PRKey) {
        guard let reads = ahead[pr], reads.head == nil, reads.talk == nil else { return }
        ahead[pr] = nil
        readAhead()
    }

    // MARK: - The reads

    @discardableResult
    private func startHead(_ pr: PRKey) -> Task<PRHead, any Error> {
        let poll = links.list().lastPoll
        let read = Task { [links] in
            do {
                let head = try await links.head(pr)
                try Task.checkCancellation()
                let at = now()
                let new = Reading.whole(head, at: at)
                keep(pr) { $0.head = Kept(reading: new, at: at, poll: poll) }
                if self.pr == pr {
                    self.head = new
                    isHeadOld = false
                    isHeadKept = false
                    headRead = nil
                    onHead()
                } else {
                    ahead[pr]?.head = nil
                    ended(pr)
                }
                return head
            } catch {
                guard !Task.isCancelled else { throw error }
                change(pr) { $0.head?.isOld = true }
                if self.pr == pr {
                    headRead = nil
                    isHeadOld = head?.value != nil
                    if !isHeadOld { head = .unread(Self.reason(error)) }
                } else {
                    ahead[pr]?.head = nil
                    ended(pr)
                }
                throw error
            }
        }
        if self.pr == pr { headRead = read } else { ahead[pr]?.head = read }
        return read
    }

    private func startTalk(_ pr: PRKey) {
        let poll = links.list().lastPoll
        // What's said from here on can be missing in the answer.
        let at = now()
        let read = Task { [links] in
            do {
                let talk = try await links.talk(pr)
                try Task.checkCancellation()
                let new: Reading<FullPR> =
                    talk.truncated ? .part(talk, at: at) : .whole(talk, at: at)
                keep(pr) { $0.talk = Kept(reading: new, at: at, poll: poll) }
                if self.pr == pr {
                    self.talk = new
                    isTalkOld = false
                    isTalkKept = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                change(pr) { $0.talk?.isOld = true }
                if self.pr == pr {
                    isTalkOld = talk?.value != nil
                    if !isTalkOld { talk = .unread(Self.reason(error)) }
                }
            }
            if self.pr == pr {
                talkRead = nil
            } else {
                ahead[pr]?.talk = nil
                ended(pr)
            }
        }
        if self.pr == pr { talkRead = read } else { ahead[pr]?.talk = read }
    }

    // One that was read ahead never pushes out the one that's open.
    private func keep(_ pr: PRKey, _ new: (inout Entry) -> Void) {
        touch(pr)
        change(pr, new)
        if let open = self.pr, open != pr { touch(open) }
    }

    static func reason(_ error: any Error) -> String? {
        (error as? GitHubError)?.message ?? (error as? RepoError)?.message
    }
}
