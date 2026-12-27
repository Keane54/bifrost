// What GitHub says about the open pull request (docs/behaviour/review-window.md, "What's read"):
// how it is, for Overview, Checks and the line in Files about a new commit, and what's been said in
// it. It's read when you open it and again after each look at GitHub. A read that fails leaves the
// one before up, and with none before it the views say that it couldn't be read.
//
// The last read of each stays in memory (KeptFacts), so going back shows it at once. The list is
// read ahead for the same reason, and so is the one under a resting pointer. None of that decides a
// write: each write reads GitHub itself first.
import BifrostFoundation
import BifrostReviews
import Foundation
import Observation

@MainActor
@Observable
package final class PRFacts {
    // For how long a read is new enough to do without another one, how long the pointer rests on a
    // row before it's read ahead, and how many are at once.
    static let age: TimeInterval = 60
    static let rest = Duration.milliseconds(200)
    static let mostAhead = 2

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
    // Nothing is read, for the one that's open or ahead.
    var isIdle: Bool { !isReading && ahead.isEmpty }
    // Both have an answer or have failed, now or when you were here last.
    var isRead: Bool { head != nil && talk != nil }
    // GitHub answered about the one that's open.
    @ObservationIgnored var onHead: () -> Void = {}
    // The reading ahead went on or ended, so what waits for it can have its turn (FilesAhead).
    @ObservationIgnored var onAhead: () -> Void = {}

    private var kept: KeptFacts { links.kept }
    // Whose they are.
    package var account: String? { kept.account }
    @ObservationIgnored private var ahead: [PRKey: Reads] = [:]
    // The row under the pointer, and whether it's been there for long enough.
    @ObservationIgnored private var pointed: PRKey?
    @ObservationIgnored private var hasRested = false
    @ObservationIgnored let resting: TimerSlot

    // The rows of the list that are read ahead, in its order.
    @ObservationIgnored var order: () -> [PRQueueRow] = { [] }
    @ObservationIgnored private(set) var isUp = false
    // The ones that have had their turn since the last look at GitHub, and the ones that couldn't
    // be read then.
    @ObservationIgnored private var tried: Set<PRKey> = []
    @ObservationIgnored private var failed: Set<PRKey> = []
    // The next one would fail as well, so the list waits for the next look.
    @ObservationIgnored private(set) var isHeldUp = false

    init(links: ReviewPageLinks, clock: any Clock<Duration>, now: @escaping () -> Date) {
        self.links = links
        self.now = now
        resting = TimerSlot(clock: clock)
    }

    // The window is up, so the list can be read ahead.
    func start() {
        guard !isUp else { return }
        isUp = true
        readAhead()
    }

    // What's kept is up at once, and it's only read again when it isn't new enough. A read that
    // was started ahead goes on as this one's.
    func open(_ new: PRKey) {
        stopReads()
        checkAccount()
        pr = new
        looked()
        let last = kept.touch(new)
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
        isUp = false
        stopAll()
    }

    private func stopAll() {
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
        guard looked() else { return }
        read()
        readAhead()
    }

    // True when the list is from another look at GitHub. What has left it goes, and the rest can be
    // read ahead again.
    @discardableResult
    private func looked() -> Bool {
        let list = links.list()
        guard let last = list.lastPoll, last != poll else { return false }
        poll = last
        tried = []
        isHeldUp = false
        if list.phase == .on { kept.drop { $0 != pr && list.queue[$0] == nil } }
        return true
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
        kept.change(pr) { $0.talk?.isOld = true }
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
        if headRead == nil, let pr, let last = kept[pr]?.head, isFresh(last),
            let head = last.reading.value
        {
            return head
        }
        return try await freshHead()
    }

    // MARK: - What's kept

    // From the same look at GitHub as the list and less than a minute old. While Bifrost looks
    // again, as it does after each write, nothing counts as new.
    private func isFresh<Value>(_ last: KeptFacts.Read<Value>?) -> Bool {
        guard let last, !last.isOld else { return false }
        let list = links.list()
        let age = now().timeIntervalSince(last.at)
        return last.poll == list.lastPoll && !list.isRefreshing && age >= 0 && age < Self.age
    }

    // Both reads of it are there, for a test.
    func isKept(_ pr: PRKey) -> Bool {
        kept[pr].map { $0.head != nil && $0.talk != nil } ?? false
    }

    // True when somebody else has signed in, and then nothing that was read stays.
    @discardableResult
    private func checkAccount() -> Bool {
        guard kept.belongs(to: links.list().account) else { return false }
        stopAll()
        tried = []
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

    // One that has to wait for its turn starts when another is done.
    private func readAhead() {
        defer { onAhead() }
        while ahead.count < Self.mostAhead, let next = nextAhead() {
            ahead[next.pr] = Reads()
            failed.remove(next.pr)
            if next.head { startHead(next.pr) }
            if next.talk { startTalk(next.pr) }
        }
    }

    // The one under the pointer goes first, if it's still there. The list waits for the one that's
    // open, and only has its turn for what isn't kept or has changed since.
    private func nextAhead() -> (pr: PRKey, head: Bool, talk: Bool)? {
        if hasRested, let next = pointed, next != pr, ahead[next] == nil {
            let last = kept[next]
            let (head, talk) = (!isFresh(last?.head), !isFresh(last?.talk))
            if head || talk {
                // Once is enough for as long as the pointer stays, also when it fails.
                hasRested = false
                return (next, head, talk)
            }
        }
        guard isUp, !isReading, !isHeldUp else { return nil }
        let rows = order().filter { $0.id != pr && ahead[$0.id] == nil && !tried.contains($0.id) }
        // One that failed goes last, or it could keep the others from their turn at every look.
        for row in rows.filter({ !failed.contains($0.id) })
            + rows.filter({ failed.contains($0.id) })
        {
            let last = kept[row.id]
            let head = last?.head?.holds(for: row.stamp) != true
            let talk = last?.talk?.holds(for: row.stamp) != true
            // It never takes the place of another one.
            guard head || talk, last != nil || kept.count + ahead.count < KeptFacts.most else {
                continue
            }
            return (row.id, head, talk)
        }
        return nil
    }

    private func ended(_ pr: PRKey) {
        guard let reads = ahead[pr], reads.head == nil, reads.talk == nil else { return }
        ahead[pr] = nil
        tried.insert(pr)
        readAhead()
    }

    // GitHub's limits, the network and gh itself are in the way of the others as well.
    private func failed(_ pr: PRKey, _ error: any Error) {
        failed.insert(pr)
        guard let error = error as? GitHubError else { return }
        if error.passes || error == .notInstalled || error == .notLoggedIn { isHeldUp = true }
    }

    // MARK: - The reads

    @discardableResult
    private func startHead(_ pr: PRKey) -> Task<PRHead, any Error> {
        let list = links.list()
        let (poll, stamp) = (list.lastPoll, list.queue[pr]?.stamp)
        let read = Task { [links] in
            do {
                let head = try await links.head(pr)
                try Task.checkCancellation()
                let at = now()
                let new = Reading.whole(head, at: at)
                keep(pr) { $0.head = .init(reading: new, at: at, poll: poll, stamp: stamp) }
                if self.pr == pr {
                    self.head = new
                    isHeadOld = false
                    isHeadKept = false
                    headRead = nil
                    onHead()
                    readAhead()
                } else {
                    ahead[pr]?.head = nil
                    ended(pr)
                }
                return head
            } catch {
                guard !Task.isCancelled else { throw error }
                kept.change(pr) { $0.head?.isOld = true }
                failed(pr, error)
                if self.pr == pr {
                    headRead = nil
                    isHeadOld = head?.value != nil
                    if !isHeadOld { head = .unread(Self.reason(error)) }
                    readAhead()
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
        let list = links.list()
        let (poll, stamp) = (list.lastPoll, list.queue[pr]?.stamp)
        // What's said from here on can be missing in the answer.
        let at = now()
        let read = Task { [links] in
            do {
                let talk = try await links.talk(pr)
                try Task.checkCancellation()
                let new: Reading<FullPR> =
                    talk.truncated ? .part(talk, at: at) : .whole(talk, at: at)
                keep(pr) { $0.talk = .init(reading: new, at: at, poll: poll, stamp: stamp) }
                if self.pr == pr {
                    self.talk = new
                    isTalkOld = false
                    isTalkKept = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                kept.change(pr) { $0.talk?.isOld = true }
                failed(pr, error)
                if self.pr == pr {
                    isTalkOld = talk?.value != nil
                    if !isTalkOld { talk = .unread(Self.reason(error)) }
                }
            }
            if self.pr == pr {
                talkRead = nil
                readAhead()
            } else {
                ahead[pr]?.talk = nil
                ended(pr)
            }
        }
        if self.pr == pr { talkRead = read } else { ahead[pr]?.talk = read }
    }

    // One that was read ahead never pushes out the one that's open.
    private func keep(_ pr: PRKey, _ new: (inout KeptFacts.Entry) -> Void) {
        kept.touch(pr)
        kept.change(pr, new)
        if let open = self.pr, open != pr { kept.touch(open) }
    }

    static func reason(_ error: any Error) -> String? {
        (error as? GitHubError)?.message ?? (error as? RepoError)?.message
    }
}
