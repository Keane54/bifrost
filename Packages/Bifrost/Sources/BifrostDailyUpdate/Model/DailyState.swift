import BifrostFoundation
import Foundation

// The state of the Daily update: state.json in the folder of the Daily update. A time in the file
// is milliseconds since 1970 (Stamps); in the code it is a Date. Each change is a mutating method
// with no I/O.

// One ticket or one merged PR in a draft.
package struct DailyItem: Sendable, Equatable, Codable {
    package enum Kind: String, Sendable, Codable {
        case ticket, pr
    }

    package var kind: Kind
    package var id: String
    package var title: String
    package var from: String?
    package var to: String?
    package var url: String?

    package init(
        kind: Kind, id: String, title: String, from: String? = nil, to: String? = nil,
        url: String? = nil
    ) {
        self.kind = kind
        self.id = id
        self.title = title
        self.from = from
        self.to = to
        self.url = url
    }

    private enum Key: String, CodingKey {
        case kind, id, title, from, to, url
    }

    // A bad optional text is dropped. A bad kind, id or title throws, and the list drops the item.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        kind = try container.decode(Kind.self, forKey: .kind)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        from = try? container.decode(String.self, forKey: .from)
        to = try? container.decode(String.self, forKey: .to)
        url = try? container.decode(String.self, forKey: .url)
    }
}

// What the panel shows for one area.
package struct AreaView: Sendable, Equatable, Codable {
    package var items: [DailyItem]
    package var moved: Bool
    package var draft: String
    // True when the user changed the draft.
    package var edited: Bool
    // A newer draft that Bifrost keeps apart from the draft that the user changed.
    package var pending: String?
    // The work behind the pending draft. The text that shows doesn't rest on it.
    package var pendingWork: AreaWork?
    // The start of the run that made the items.
    package var since: Date?
    // When the draft was read, and the pending one.
    package var read: Date?
    package var pendingRead: Date?
    // The user copied it to post it, so only a Refresh or a Redo writes it again today.
    package var copied = false

    package init(
        items: [DailyItem] = [], moved: Bool = false, draft: String, edited: Bool = false,
        pending: String? = nil, since: Date? = nil
    ) {
        self.items = items
        self.moved = moved
        self.draft = draft
        self.edited = edited
        self.pending = pending
        self.since = since
    }

    private enum Key: String, CodingKey {
        case items, moved, draft, edited, pending, since
        case pendingWork, read, pendingRead, copied
    }

    // A view with no draft text is not a view: the decode throws, and the state drops it.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        draft = try container.decode(String.self, forKey: .draft)
        edited = (try? container.decode(Bool.self, forKey: .edited)) ?? false
        moved = (try? container.decode(Bool.self, forKey: .moved)) ?? false
        items = Lists.items(container, forKey: .items)
        pending = try? container.decode(String.self, forKey: .pending)
        since = Stamps.decodeOne(container, forKey: .since)
        pendingWork = try? container.decode(AreaWork.self, forKey: .pendingWork)
        read = Stamps.decodeOne(container, forKey: .read)
        pendingRead = Stamps.decodeOne(container, forKey: .pendingRead)
        copied = (try? container.decode(Bool.self, forKey: .copied)) ?? false
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(items, forKey: .items)
        try container.encode(moved, forKey: .moved)
        try container.encode(draft, forKey: .draft)
        try container.encode(edited, forKey: .edited)
        try container.encodeIfPresent(pending, forKey: .pending)
        try container.encodeIfPresent(since.map(Stamps.milliseconds), forKey: .since)
        try container.encodeIfPresent(pendingWork, forKey: .pendingWork)
        try container.encodeIfPresent(read.map(Stamps.milliseconds), forKey: .read)
        try container.encodeIfPresent(pendingRead.map(Stamps.milliseconds), forKey: .pendingRead)
        if copied { try container.encode(copied, forKey: .copied) }
    }

    mutating func dropPending() {
        (pending, pendingWork, pendingRead) = (nil, nil, nil)
    }
}

// The result of a run for one area.
package struct DailyAreaResult: Sendable, Equatable {
    package var id: String
    package var moved: Bool
    package var items: [DailyItem]
    package var draft: String
    // What's behind the draft, for a run from the picked repositories.
    package var work: AreaWork?

    package init(
        id: String, moved: Bool, items: [DailyItem], draft: String, work: AreaWork? = nil
    ) {
        self.work = work
        self.id = id
        self.moved = moved
        self.items = items
        self.draft = draft
    }
}

// The reason that a run failed.
package enum FailureCode: String, Sendable, Codable, CaseIterable {
    case noUser = "no-user"
    case sourceUnavailable = "source-unavailable"
    case toolDenied = "tool-denied"
    case badResult = "bad-result"
    case timeout
    case claudeFailed = "claude-failed"
    case nothingToRead = "nothing-to-read"
    case reposMissing = "repos-missing"
    case gitHubMissing = "github-missing"
    case agentTooOld = "agent-too-old"
    case notSealed = "not-sealed"

    // The text for the panel and the Event log. server is the name of the connection. detail is
    // the status of the server, or the short reason of a failed claude.
    package func text(detail: String? = nil, server: String? = nil) -> String {
        let place = "Settings > Daily update"
        let detail = detail.flatMap { $0.isEmpty ? nil : $0 }
        switch self {
        case .nothingToRead:
            return "Choose a ticket source or turn on merged PRs in \(place)."
        case .reposMissing:
            return "Bifrost couldn't read any of your repositories. Check them in \(place)."
        case .gitHubMissing:
            let text = "Bifrost couldn't read your pull requests."
            return detail.map { "\(text) \($0)" } ?? text
        case .agentTooOld:
            return "Your daily update needs a newer Claude Code. Update it, then refresh."
        case .notSealed:
            return "Bifrost couldn't run the agent safely, so there's no draft. "
                + "Update Claude Code, then refresh."
        case .sourceUnavailable:
            let name = server.flatMap { $0.isEmpty ? nil : $0 } ?? "the ticket source"
            if let text = ConnectionProblem(name, detail ?? "").text { return text }
            let reason = detail.map { " (\($0))" } ?? ""
            return "Bifrost couldn't reach \(name)\(reason). Check it in Claude Code with /mcp."
        case .noUser:
            return "Not found on the board. Add your name, email or ID in \(place)."
        case .toolDenied:
            return
                "The run needed a tool that it isn't allowed to use. Check the tools in \(place)."
        case .badResult:
            return
                "Couldn't use the agent's answer. Refresh to try again."
        case .timeout:
            return "The run took more than 5 minutes, so Bifrost stopped it."
        case .claudeFailed:
            let text = "Claude Code couldn't run the daily update."
            return detail.map { "\(text) \($0)" } ?? text
        }
    }
}

// The last run: when it ran, and why it failed.
package struct DailyRun: Sendable, Equatable, Codable {
    package var at: Date
    package var ok: Bool
    package var failure: FailureCode?
    package var detail: String?
    // The connection that stopped it, when that isn't the ticket source.
    package var server: String?

    package init(
        at: Date, ok: Bool, failure: FailureCode? = nil, detail: String? = nil,
        server: String? = nil
    ) {
        self.at = at
        self.ok = ok
        self.failure = failure
        self.detail = detail
        self.server = server
    }

    private enum Key: String, CodingKey {
        case at, ok, failure, detail, server
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        guard let at = Stamps.decodeOne(container, forKey: .at) else {
            throw DecodingError.dataCorruptedError(
                forKey: .at, in: container, debugDescription: "Not a time.")
        }
        self.at = at
        ok = try container.decode(Bool.self, forKey: .ok)
        failure = try? container.decode(FailureCode.self, forKey: .failure)
        detail = try? container.decode(String.self, forKey: .detail)
        server = try? container.decode(String.self, forKey: .server)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(Stamps.milliseconds(at), forKey: .at)
        try container.encode(ok, forKey: .ok)
        try container.encodeIfPresent(failure, forKey: .failure)
        try container.encodeIfPresent(detail, forKey: .detail)
        try container.encodeIfPresent(server, forKey: .server)
    }
}

// One send of an area. The next period starts where the sent draft stopped reading, not at the
// send, or the work between the two would never be reported.
package struct SendMark: Sendable, Equatable {
    // The value of lastSent for this send. Another version of Bifrost only knows lastSent, so a
    // mark counts only while the two are the same.
    package var sent: Date
    package var readTo: Date
}

// An update as it was sent.
package struct SentUpdate: Sendable, Equatable {
    package var area: String
    package var at: Date
    package var text: String
}

package struct DailyState: Sendable, Equatable, Codable {
    // How many sent updates stay in the file.
    package static let keptUpdates = 10
    // After a failed run, a draft that's older than this is from another day, so a send isn't
    // taken as a send of it.
    static let staleDraft: TimeInterval = 12 * 3600
    // How far back the next draft reads again at most, for what a run couldn't read. GitHub can be
    // missing for good, and the period would grow every day.
    static let longestAgain: TimeInterval = 7 * 86400

    package var marks: DayMarks
    // The area ID to the time of the last send, and of the send before it (for Undo).
    package var lastSent: [String: Date]
    package var prevSent: [String: Date]
    package var areas: [String: AreaView]
    // The items that no area claimed.
    package var unplaced: [DailyItem]
    package var lastRun: DailyRun?
    // How far the draft that an area shows had read, and the draft that waits beside it. The next
    // one starts there. When something couldn't be read, it's the start of that draft's period.
    package var readTo: [String: Date] = [:]
    package var pendingReadTo: [String: Date] = [:]
    // The last two sends of each area, so an Undo finds the one before.
    package var sends: [String: [SendMark]] = [:]
    // The last updates that were sent, oldest first.
    package var updates: [SentUpdate] = []
    // What the last run couldn't read.
    package var notices: [DailyNotice] = []
    // What the updates that were sent said about each piece of work, and the pieces that the user
    // left out until there's something new about them.
    package var covered: [Covered] = []
    // What's behind the draft of each area, and what the last run found that's in none.
    package var work: [String: AreaWork] = [:]
    package var day: DayWork?
    // What the user added themselves and hasn't sent yet.
    package var notes: [Piece] = []
    // The IDs of the pieces that the user left out today.
    package var leftOut: [String] = []
    // True after "Longer".
    package var isLonger = false
    // The version of the agent that didn't run sealed. Nothing is sent to it again.
    package var refusedAgent: String?
    // The fields of the file that this app does not know. A save writes them again.
    package var unknown = UnknownFields()

    package static let empty = DailyState(marks: .fresh(""))

    package init(
        marks: DayMarks, lastSent: [String: Date] = [:], prevSent: [String: Date] = [:],
        areas: [String: AreaView] = [:], unplaced: [DailyItem] = [], lastRun: DailyRun? = nil
    ) {
        self.marks = marks
        self.lastSent = lastSent
        self.prevSent = prevSent
        self.areas = areas
        self.unplaced = unplaced
        self.lastRun = lastRun
    }

    // Where the next draft of the area starts: where the sent draft stopped reading, else the last
    // send, or nil with no send.
    package func start(of id: String) -> Date? {
        guard let last = lastSent[id] else { return nil }
        return sends[id]?.last { $0.sent == last }?.readTo ?? last
    }

    // MARK: The changes

    // A new day gives fresh marks. A draft that the user changed on an earlier day is not kept
    // apart any more, so the run of the new day replaces it.
    package mutating func rollDay(to today: String) {
        guard marks.date != today else { return }
        for id in areas.keys {
            areas[id]?.dropPending()
            areas[id]?.edited = false
            areas[id]?.copied = false
        }
        pendingReadTo = [:]
        for id in work.keys { work[id]?.closedNotes = nil }
        // A note that was left out stays out until the user puts it back.
        leftOut.removeAll { id in !notes.contains { $0.id == id } }
        marks = .fresh(today)
    }

    // A run replaces the items of each area and its draft. A draft that the user changed stays,
    // and a different new draft waits beside it as the pending draft. An area that was sent today
    // stays as it was sent, and one that was copied stays as it was copied. since gives the start
    // of the run for an area, and readTo the time up to which the run read. isPartial is true when
    // it couldn't read something. With the work behind a changed draft known, the new one goes into
    // it sentence by sentence (DraftMerge).
    package mutating func apply(
        run results: [DailyAreaResult], unplaced: [DailyItem], at: Date,
        since: [String: Date] = [:], readTo time: Date? = nil, isPartial: Bool = false,
        template: DraftTemplate = DraftTemplate("")
    ) {
        for result in results
        where marks.sent[result.id] == nil && areas[result.id]?.copied != true {
            var view = AreaView(
                items: result.items, moved: result.moved, draft: result.draft,
                since: since[result.id])
            view.read = time
            let reached = Self.reached(time, from: since[result.id], isPartial: isPartial)
            let before = work[result.id]
            setWork(result.work, of: result.id)
            if let old = areas[result.id], old.edited, let before, let new = result.work {
                let merged = DraftMerge.merge(new, into: before, draft: old.draft, template)
                view.draft = merged.draft
                view.edited = true
                setWork(merged.work, of: result.id)
            } else if let old = areas[result.id], old.edited {
                view.draft = old.draft
                view.edited = true
                if result.draft != old.draft {
                    view.pending = result.draft
                    (view.pendingWork, view.pendingRead) = (result.work, time)
                    view.read = old.read
                    setWork(nil, of: result.id)
                }
            }
            // The user's own text still only covers what they had read when they wrote it.
            if view.pending == nil {
                readTo[result.id] = reached
                pendingReadTo[result.id] = nil
            } else {
                pendingReadTo[result.id] = reached
            }
            areas[result.id] = view
        }
        self.unplaced = unplaced
        lastRun = DailyRun(at: at, ok: true)
    }

    // How far a run got. One that couldn't read something is read again from its start by the next
    // draft, and what was told by then doesn't come back (covered).
    private static func reached(_ time: Date?, from since: Date?, isPartial: Bool) -> Date? {
        guard isPartial, let time, let since else { return time }
        return max(since, time.addingTimeInterval(-longestAgain))
    }

    // Redo replaces the area of its own tab, also a draft that the user changed.
    package mutating func redo(
        _ result: DailyAreaResult, since: Date? = nil, readTo time: Date? = nil,
        isPartial: Bool = false
    ) {
        readTo[result.id] = Self.reached(time, from: since, isPartial: isPartial)
        pendingReadTo[result.id] = nil
        setWork(result.work, of: result.id)
        var view = AreaView(
            items: result.items, moved: result.moved, draft: result.draft, since: since)
        view.read = time
        areas[result.id] = view
    }

    package mutating func editDraft(_ id: String, text: String) {
        areas[id]?.draft = text
        areas[id]?.edited = true
    }

    // Take the pending draft in place of the draft of the user.
    package mutating func usePending(_ id: String) {
        guard var view = areas[id], let pending = view.pending else { return }
        view.draft = pending
        view.read = view.pendingRead
        view.edited = false
        setWork(view.pendingWork, of: id)
        view.dropPending()
        areas[id] = view
        readTo[id] = pendingReadTo.removeValue(forKey: id)
    }

    // Keep the draft of the user and drop the pending draft.
    package mutating func keepMine(_ id: String) {
        areas[id]?.dropPending()
        pendingReadTo[id] = nil
    }

    package mutating func markSent(_ id: String, at: Date) {
        prevSent[id] = lastSent[id]
        lastSent[id] = at
        marks.sent[id] = at
        cover(id, at: at)
        let mark = SendMark(sent: at, readTo: readTo[id].map { min($0, at) } ?? at)
        sends[id] = Array(((sends[id] ?? []) + [mark]).suffix(2))
        if let text = areas[id]?.draft, !text.isEmpty {
            updates = Array((updates + [SentUpdate(area: id, at: at, text: text)])
                .suffix(Self.keptUpdates))
        }
    }

    package mutating func undoSent(_ id: String) {
        if let last = lastSent[id] {
            sends[id]?.removeAll { $0.sent == last }
            updates.removeAll { $0.area == id && $0.at == last }
            uncover(id, sent: last)
        }
        lastSent[id] = prevSent[id]
        prevSent[id] = nil
        marks.sent[id] = nil
    }

    // Skip today for all areas.
    package mutating func setSkipped(_ skipped: Bool) { marks.skipped = skipped }

    package mutating func failRun(
        at: Date, _ failure: FailureCode, detail: String? = nil, server: String? = nil
    ) {
        lastRun = DailyRun(at: at, ok: false, failure: failure, detail: detail, server: server)
        // With no draft of today, what the user sends is their own, and it covers all of it.
        readTo = readTo.filter { id, value in
            at.timeIntervalSince(areas[id]?.read ?? value) < Self.staleDraft
        }
    }

    // MARK: Codable

    private enum Key: String, CodingKey {
        case version, marks, lastSent, prevSent, areas, unplaced, lastRun
        case readTo, pendingReadTo, sends, updates, notices, covered
        case work, day, notes, leftOut, isLonger, refusedAgent
    }

    // The decode never fails on a bad part: a bad part gives its empty value, and a bad item or a
    // bad area is dropped. A file whose version is not 1 gives the empty state.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        self = .empty
        unknown = try UnknownFields(from: decoder, known: Key.self)
        guard (try? container.decode(Int.self, forKey: .version)) == 1 else { return }
        marks = (try? container.decode(DayMarks.self, forKey: .marks)) ?? .fresh("")
        lastSent = Stamps.decode(container, forKey: .lastSent)
        prevSent = Stamps.decode(container, forKey: .prevSent)
        let views = try? container.decode([String: Lenient<AreaView>].self, forKey: .areas)
        areas = (views ?? [:]).compactMapValues(\.decoded)
        unplaced = Lists.items(container, forKey: .unplaced)
        lastRun = try? container.decode(DailyRun.self, forKey: .lastRun)
        readTo = Stamps.decode(container, forKey: .readTo)
        pendingReadTo = Stamps.decode(container, forKey: .pendingReadTo)
        // An older Bifrost only kept how far a draft had read, which was the same time.
        for (id, time) in readTo where areas[id]?.read == nil { areas[id]?.read = time }
        let sends = try? container.decode([String: Lenient<[SendMark]>].self, forKey: .sends)
        self.sends = (sends ?? [:]).compactMapValues(\.decoded)
        updates = Lists.values(container, forKey: .updates)
        notices = Lists.values(container, forKey: .notices)
        covered = Lists.values(container, forKey: .covered)
        let work = try? container.decode([String: Lenient<AreaWork>].self, forKey: .work)
        self.work = (work ?? [:]).compactMapValues(\.decoded)
        day = try? container.decode(DayWork.self, forKey: .day)
        notes = Lists.values(container, forKey: .notes)
        leftOut = Lists.values(container, forKey: .leftOut)
        isLonger = (try? container.decode(Bool.self, forKey: .isLonger)) ?? false
        refusedAgent = try? container.decode(String.self, forKey: .refusedAgent)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(1, forKey: .version)
        try container.encode(marks, forKey: .marks)
        try container.encode(Stamps.milliseconds(lastSent), forKey: .lastSent)
        try container.encode(Stamps.milliseconds(prevSent), forKey: .prevSent)
        try container.encode(areas, forKey: .areas)
        try container.encode(unplaced, forKey: .unplaced)
        // The file has "lastRun": null for no run.
        try container.encode(lastRun, forKey: .lastRun)
        // The rest came later, and a file with none of it keeps the form it had.
        if !readTo.isEmpty { try container.encode(Stamps.milliseconds(readTo), forKey: .readTo) }
        if !pendingReadTo.isEmpty {
            try container.encode(Stamps.milliseconds(pendingReadTo), forKey: .pendingReadTo)
        }
        if !sends.isEmpty { try container.encode(sends, forKey: .sends) }
        if !updates.isEmpty { try container.encode(updates, forKey: .updates) }
        if !notices.isEmpty { try container.encode(notices, forKey: .notices) }
        if !covered.isEmpty { try container.encode(covered, forKey: .covered) }
        if !work.isEmpty { try container.encode(work, forKey: .work) }
        try container.encodeIfPresent(day, forKey: .day)
        if !notes.isEmpty { try container.encode(notes, forKey: .notes) }
        if !leftOut.isEmpty { try container.encode(leftOut, forKey: .leftOut) }
        if isLonger { try container.encode(isLonger, forKey: .isLonger) }
        try container.encodeIfPresent(refusedAgent, forKey: .refusedAgent)
        try unknown.encode(to: encoder)
    }
}

extension SendMark: Codable {
    private enum Key: String, CodingKey { case sent, readTo }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        sent = try Stamps.required(container, forKey: .sent)
        readTo = try Stamps.required(container, forKey: .readTo)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(Stamps.milliseconds(sent), forKey: .sent)
        try container.encode(Stamps.milliseconds(readTo), forKey: .readTo)
    }
}

extension SentUpdate: Codable {
    private enum Key: String, CodingKey { case area, at, text }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        area = try container.decode(String.self, forKey: .area)
        at = try Stamps.required(container, forKey: .at)
        text = try container.decode(String.self, forKey: .text)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(area, forKey: .area)
        try container.encode(Stamps.milliseconds(at), forKey: .at)
        try container.encode(text, forKey: .text)
    }
}

// What a run found that's in no draft.
package struct DayWork: Sendable, Equatable, Codable {
    // Pieces that fit no area.
    package var unplaced: [Piece] = []
    // The tickets that the agent looked up on the board.
    package var tickets: [String] = []
    // Nothing had happened at all, so no agent was asked.
    package var isEmpty = false

    package init() {}
}

// MARK: - The edges of the file

// A time in the file is milliseconds since 1970. A value that is not a number, or that is
// larger than the limit, is dropped.
enum Stamps {
    static func date(_ milliseconds: Double) -> Date {
        Date(timeIntervalSince1970: milliseconds / 1000)
    }

    // The largest size of a stored time: the range of a JavaScript Date. A larger value is read as
    // missing.
    static let limit = 8.64e15

    // A Date outside the limit gives the limit, so the conversion to Int never traps.
    static func milliseconds(_ date: Date) -> Int {
        let value = (date.timeIntervalSince1970 * 1000).rounded()
        guard value.isFinite else { return 0 }
        return Int(max(-limit, min(limit, value)))
    }

    static func milliseconds(_ dates: [String: Date]) -> [String: Int] {
        dates.mapValues(milliseconds)
    }

    static func decode<Key: CodingKey>(
        _ container: KeyedDecodingContainer<Key>, forKey key: Key
    ) -> [String: Date] {
        let numbers = try? container.decode([String: Lenient<Double>].self, forKey: key)
        return (numbers ?? [:]).compactMapValues {
            $0.decoded.flatMap { abs($0) <= limit ? $0 : nil }
        }
        .mapValues(date)
    }

    static func decodeOne<Key: CodingKey>(
        _ container: KeyedDecodingContainer<Key>, forKey key: Key
    ) -> Date? {
        guard let number = try? container.decode(Double.self, forKey: key), abs(number) <= limit
        else { return nil }
        return date(number)
    }

    // The time of the key. A value that's missing or bad throws, and the list drops its item.
    static func required<Key: CodingKey>(
        _ container: KeyedDecodingContainer<Key>, forKey key: Key
    ) throws -> Date {
        guard let date = decodeOne(container, forKey: key) else {
            throw DecodingError.dataCorruptedError(
                forKey: key, in: container, debugDescription: "Not a time.")
        }
        return date
    }
}

enum Lists {
    // The good items of a list. A bad item is dropped. A value that is no list gives no items.
    static func items<Key: CodingKey>(
        _ container: KeyedDecodingContainer<Key>, forKey key: Key
    ) -> [DailyItem] {
        values(container, forKey: key)
    }

    static func values<Key: CodingKey, Value: Decodable>(
        _ container: KeyedDecodingContainer<Key>, forKey key: Key
    ) -> [Value] {
        let list = try? container.decode([Lenient<Value>].self, forKey: key)
        return (list ?? []).compactMap(\.decoded)
    }
}
