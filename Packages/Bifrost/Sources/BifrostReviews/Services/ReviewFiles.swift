// The files of your own reviews, one for each PR: ~/.bifrost/reviews/prs/<owner>/<name>/<n>.json
// (SavedReview; docs/behaviour/reviews.md, "What's saved of your review"). The Reviews store owns
// them, so they're only open while it holds the lock of the Reviews folder.
// - The open reads every file, as an unsent text or a review that may have reached GitHub counts
//   from the start. A file with nothing left in it goes then.
// - What you type changes the value at once and its file within a second (type), so a fast typist
//   doesn't make a write for each key. Closing the store writes what still waits. Something that
//   has to be on disk before Bifrost goes on uses save, which says whether it is. A quit writes
//   what still waits before anything else ends (writeNow).
// - Each write is a whole new file that takes the old one's place, and the folder is synced after
//   it, so a crash or a power cut leaves the old text or the new one. A write that failed runs
//   again by itself (SaveQueue), once more as the store closes, and until one works the PR is in
//   unsaved, so its window can say so. The text stays as it was typed meanwhile.
// - A file that Bifrost can't make sense of moves aside under a new name, and the panel says so.
//   One it can't move or read, and one of a later version, stays as it is: nothing is saved for
//   that PR, and a review that needs a record first isn't sent.
import BifrostFoundation
import Foundation
import Observation

@MainActor
@Observable
package final class ReviewFiles {
    // How long a typed text can wait for its write.
    nonisolated package static let typingWait = Duration.seconds(1)
    nonisolated private static let what = "a review you're writing"

    // The value of one file as the store saves it.
    private struct Stored: Encodable, Sendable {
        let pr: PRKey
        let review: SavedReview

        func encode(to encoder: any Encoder) throws {
            try review.json(pr).encode(to: encoder)
        }
    }

    // The files as the open found them.
    struct Opened: Sendable {
        var reviews: [PRKey: SavedReview] = [:]
        // The name that each file Bifrost couldn't make sense of has now.
        var movedAside: [PRKey: String] = [:]
        // The PRs whose file Bifrost leaves alone.
        var shut: [PRKey: SavedReview.Shut] = [:]
        // True when the folder couldn't be listed, so any PR may have a file nobody has read.
        var allShut = false
    }

    private var reviews: [PRKey: SavedReview]
    private var movedAside: [PRKey: String]
    // The PRs whose last write failed, so what you've typed there would be gone after a restart.
    package private(set) var unsaved: Set<PRKey> = []
    // Who you don't want to ask for a review again with the fixes in your draft. The file doesn't
    // have it, and it goes once the draft and what was made of it are gone.
    package var unasked: [PRKey: Set<AskedReviewer>] = [:]
    @ObservationIgnored private let shut: [PRKey: SavedReview.Shut]
    @ObservationIgnored private let allShut: Bool
    @ObservationIgnored private let layout: ReviewsLayout
    @ObservationIgnored private let log: any StoreLog
    @ObservationIgnored private let steps: WriteSteps
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var queues: [PRKey: SaveQueue<Stored>] = [:]
    // The write of each PR whose text changed in the last second.
    @ObservationIgnored private var timers: [PRKey: TimerSlot] = [:]
    @ObservationIgnored private var closed = false

    init(
        _ opened: Opened, layout: ReviewsLayout, log: any StoreLog, steps: WriteSteps,
        clock: any Clock<Duration>
    ) {
        reviews = opened.reviews
        movedAside = opened.movedAside
        shut = opened.shut
        allShut = opened.allShut
        self.layout = layout
        self.log = log
        self.steps = steps.syncingFolder()
        self.clock = clock
    }

    // What's saved for the PR, or an empty review.
    package subscript(_ pr: PRKey) -> SavedReview { reviews[pr] ?? SavedReview() }

    // The PRs with something saved.
    package var prs: [PRKey] { Array(reviews.keys) }

    // The name of the file of the PR that Bifrost couldn't make sense of and moved aside at the
    // open, or nil.
    package func unreadable(_ pr: PRKey) -> String? { movedAside[pr] }

    // Why Bifrost leaves the file of the PR alone, or nil. No review of the PR goes then.
    package func shut(_ pr: PRKey) -> SavedReview.Shut? {
        shut[pr] ?? (allShut ? .unreadable : nil)
    }

    // False only when there's surely no file of the PR: with one that's shut or was moved aside, or
    // a folder nobody could list, something of the PR may still be there.
    package func mayHold(_ pr: PRKey) -> Bool {
        !self[pr].isEmpty || shut(pr) != nil || movedAside[pr] != nil
    }

    // Change what's saved of the PR now, and its file within a second.
    package func type(_ pr: PRKey, _ change: (inout SavedReview) -> Void) {
        guard apply(pr, change), shut(pr) == nil else { return }
        let timer = timers[pr] ?? TimerSlot(clock: clock)
        timers[pr] = timer
        if !timer.isRunning {
            timer.start(after: Self.typingWait) { [weak self] in self?.write(pr) }
        }
    }

    // Change what's saved of the PR, and wait until its file holds it. False when the file doesn't:
    // the write failed, Reviews closed, or the file is one Bifrost leaves alone.
    package func save(_ pr: PRKey, _ change: (inout SavedReview) -> Void) async -> Bool {
        guard !closed, shut(pr) == nil else { return false }
        apply(pr, change)
        timers[pr]?.stop()
        guard let queue = queue(pr) else { return false }
        queue.save(Stored(pr: pr, review: self[pr]))
        return await queue.saved(queue.generation)
    }

    // How long what's saved of a PR stays after the PR has gone.
    nonisolated package static let goneTime: TimeInterval = 30 * 86_400

    // A good poll came, and isGone says for a PR whether it has closed or left every list, or nil
    // when the poll can't tell. What's saved of a PR that has been gone for goneTime goes, unless
    // it holds a text you haven't sent or a review that may be on its way. Its file goes at the
    // next start.
    package func tidy(now: Date, isGone: (PRKey) -> Bool?) {
        for pr in prs where !self[pr].isEmpty {
            guard let gone = isGone(pr) else { continue }
            guard gone else {
                type(pr) { $0.goneSince = nil }
                continue
            }
            guard let since = self[pr].goneSince else {
                type(pr) { $0.goneSince = now }
                continue
            }
            if self[pr].isSpent, now.timeIntervalSince(since) >= Self.goneTime {
                type(pr) { $0 = SavedReview() }
            }
        }
    }

    // The wait of the typed text of the PR for its write, and the write itself, or nil. A test
    // waits for them.
    func typingTask(_ pr: PRKey) -> Task<Void, Never>? { timers[pr]?.task }
    func writeTask(_ pr: PRKey) -> Task<Void, Never>? { queues[pr]?.task }

    // Start the write of everything typed in the last second.
    package func writeNow() {
        for (pr, timer) in timers where timer.isRunning {
            timer.stop()
            write(pr)
        }
    }

    // Reviews closes: what still waits is written now, and what failed before is tried once more.
    // The task ends once every write has. The queues go with it, as a later try would write over
    // the file after the store has given its lock back.
    func close() -> Task<Void, Never> {
        writeNow()
        closed = true
        let saving = Array(queues.values)
        queues = [:]
        return Task { for queue in saving { await queue.retryNow() } }
    }

    // MARK: - The steps

    // True when the change changed something.
    @discardableResult
    private func apply(_ pr: PRKey, _ change: (inout SavedReview) -> Void) -> Bool {
        guard !closed else { return false }
        let old = self[pr]
        var review = old
        change(&review)
        guard review != old else { return false }
        reviews[pr] = review
        if unasked[pr] != nil, review.draft.isSpent, review.submission?.isOpen != true {
            unasked[pr] = nil
        }
        return true
    }

    private func write(_ pr: PRKey) {
        guard !closed else { return }
        queue(pr)?.save(Stored(pr: pr, review: self[pr]))
    }

    // The saves of the file of the PR, or nil when the file can't be written.
    private func queue(_ pr: PRKey) -> SaveQueue<Stored>? {
        if let queue = queues[pr] { return queue }
        let saver = FileSaver.new(layout.reviewFile(pr), what: Self.what, steps: steps, log: log)
        let queue = SaveQueue<Stored>(saver, retries: clock) { [weak self] _, saved in
            guard let self, unsaved.contains(pr) == saved else { return }
            if saved { unsaved.remove(pr) } else { unsaved.insert(pr) }
        }
        queues[pr] = queue
        return queue
    }

    // MARK: - The open

    // Read every file of the folder. The store calls it off the main actor, under its lock.
    nonisolated static func read(_ layout: ReviewsLayout, log: any StoreLog) -> Opened {
        var opened = Opened()
        let folder = layout.reviewsFolder.path(percentEncoded: false)
        let files: [URL]
        do {
            files = try jsonFiles(layout.reviewsFolder)
            log.worked(.read(file: folder))
        } catch {
            let path = folder
            let failure = FileError(error, call: .read, path: path)
            log.record(.readFailed(file: path, what: what, error: failure))
            opened.allShut = true
            return opened
        }
        for file in files {
            if file.pathExtension == "tmp" {
                removeLeftover(file)
                continue
            }
            guard let pr = pr(of: file) else { continue }
            if file.pathExtension != "json" {
                // A file that an earlier start moved aside still counts, until you delete it.
                opened.movedAside[pr] = opened.movedAside[pr] ?? file.lastPathComponent
                continue
            }
            let path = file.path(percentEncoded: false)
            let data: Data
            do {
                guard let read = try JSONFile.read(file) else { continue }
                data = read
            } catch {
                let failure = FileError(error, call: .read, path: path)
                log.record(.readFailed(file: path, what: what, error: failure))
                opened.shut[pr] = .unreadable
                continue
            }
            let read = SavedReview.read(data)
            if case .unreadable = read {} else { log.worked(.read(file: path)) }
            switch read {
            case .review(let review):
                // A file with nothing left in it goes. One that can't go does no harm.
                if review.isEmpty {
                    try? FileManager.default.removeItem(at: file)
                } else {
                    opened.reviews[pr] = review
                }
            case .later:
                opened.shut[pr] = .later
            case .unreadable:
                if let name = moveAside(file, log: log) {
                    opened.movedAside[pr] = name
                } else {
                    opened.shut[pr] = .unreadable
                }
            }
        }
        return opened
    }

    // Every file of a <owner>/<name> of the folder: each <n>.json, and what's left of a write or
    // was moved aside. A folder that isn't there has none. A name can start with a dot, as .github
    // does, so no hidden folder is passed over.
    nonisolated private static func jsonFiles(_ folder: URL) throws -> [URL] {
        func items(_ folder: URL) throws -> [URL] {
            do {
                return try FileManager.default.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: nil)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return []
            }
        }
        func folders(_ folder: URL) throws -> [URL] { try items(folder).filter(\.hasDirectoryPath) }
        return try folders(folder).flatMap(folders).flatMap(items)
    }

    // A crash in the middle of a write leaves <n>.json.<id>.tmp. It goes once a later write has
    // put the file in its place, as until then it may be the only one with your last words.
    nonisolated private static func removeLeftover(_ file: URL) {
        func changed(_ file: URL) -> Date? {
            try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        let saved = file.deletingPathExtension().deletingPathExtension()
        guard saved.pathExtension == "json", let left = changed(file), let newer = changed(saved),
            newer > left
        else { return }
        try? FileManager.default.removeItem(at: file)
    }

    // The PR of a file, by its place: <n>.json, or <n>.json.unreadable-<id>.
    nonisolated private static func pr(of file: URL) -> PRKey? {
        let parts = file.pathComponents.suffix(3)
        let name = (parts.last ?? "").split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, name.count == 2 || name.count == 3, name[1] == "json",
            name.count == 2 || name[2].hasPrefix("unreadable-")
        else { return nil }
        return PRKey(text: parts.prefix(2).joined(separator: "/") + "#" + name[0])
    }

    // Give a file that Bifrost can't make sense of a name of its own next to the old one, so
    // nothing writes over it. The result is the name, or nil when the move failed.
    nonisolated private static func moveAside(_ file: URL, log: any StoreLog) -> String? {
        let path = file.path(percentEncoded: false)
        let copy = "\(path).unreadable-\(UUID().uuidString.prefix(8).lowercased())"
        do {
            try FileManager.default.moveItem(atPath: path, toPath: copy)
        } catch {
            log.record(
                .copyFailed(
                    file: path, copy: copy, what: what,
                    error: FileError(error, call: .copy(to: copy), path: path)))
            return nil
        }
        log.record(.keptUnreadableCopy(file: path, copy: copy))
        return URL(filePath: copy).lastPathComponent
    }
}
