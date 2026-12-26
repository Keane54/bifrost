import BifrostFoundation
import BifrostLive
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

// The rule of the alerts, "one sound each time a session needs you" (docs/behaviour/alerts.md),
// over a whole day. Fixtures/alert-day.jsonl has what Claude Code says from nine to five, and
// what the user should hear and see. Everything between the two is the app's own: the parser of
// the mod's lines, the parser of the session list, the registry and the alert service. The other
// alert tests each hold one case. This one notices a sound or a notification nobody asked for,
// whichever of those lets it through.
//
// The registry polls and hears from the mod in the gaps, as in the app: a poll at each interval
// and a usage line of each session with the mod each 30 s. It ticks at each of those too, which is
// less often than in the app, so a box can escalate up to one poll late.
@MainActor
@Suite("the alerts of a day", .testTimeLimit)
struct AlertDayTests {
    // The poll of a window that doesn't show is 15 s. The other two are there so no alert hangs on
    // where a poll happens to fall. The 2 s of a window that shows would only take longer.
    @Test(arguments: [5, 15, 60])
    func theDaySoundsAndShowsWhatItShould(poll: Int) throws {
        let day = try Day()
        let heard = try Player(day, poll: poll).play()
        // A box that only the list knows of comes with the next poll, and its escalation counts
        // from there.
        let late = 2 * poll + 1
        var left = heard
        for wanted in day.expected {
            let found = left.firstIndex {
                $0.what == wanted.what && $0.from == wanted.from
                    && (wanted.at...(wanted.at + late)).contains($0.at)
            }
            if let found {
                left.remove(at: found)
            } else {
                Issue.record("Nothing came for: \(wanted)")
            }
        }
        for extra in left { Issue.record("Nobody asked for: \(extra)") }
        #expect(day.expected.count > 30)
    }
}

// A sound, or a notification with its text. from is the session of a notification. A sound and a
// summary name none.
private struct Alert: Equatable, CustomStringConvertible {
    let at: Int
    let from: String?
    let what: String

    var description: String {
        let time = [at / 3600, at / 60 % 60, at % 60]
            .map { ($0 < 10 ? "0" : "") + String($0) }.joined(separator: ":")
        return "\(time) \(what)" + (from.map { " (\($0))" } ?? "")
    }
}

// One line of the day.
private struct Moment: Decodable {
    let at: String
    let from: String?
    let sends: [JSONValue]?
    let list: [String: JSONValue]?
    let window: String?
    let expect: [String]?
}

private struct Day {
    let moments: [(at: Int, moment: Moment)]
    let expected: [Alert]

    init() throws {
        let folder = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let text = try String(
            contentsOf: folder.appending(path: "alert-day.jsonl"), encoding: .utf8)
        // The first line says what the file is.
        moments = try text.split(separator: "\n").dropFirst().map { line in
            let moment = try JSONDecoder().decode(Moment.self, from: Data(line.utf8))
            return (try Self.seconds(moment.at), moment)
        }
        expected = moments.flatMap { at, moment in
            (moment.expect ?? []).map { what in
                let isBox = what != "sound" && !what.hasSuffix("sessions require attention")
                return Alert(at: at, from: isBox ? moment.from : nil, what: what)
            }
        }
    }

    static func seconds(_ time: String) throws -> Int {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        try #require(parts.count == 3, "\(time) is no time")
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }
}

// Plays the day to the registry and the alert service, and writes down each alert.
@MainActor
private final class Player {
    // Midnight of the day, in milliseconds: 1 December 2026.
    private static let midnight = 1_796_083_200_000

    private let day: Day
    private let poll: Int
    private var registry = SessionRegistry(store: RegistryStore(), escalation: .seconds(600))
    private let notifier = FakeNotifier()
    private let clock = ManualClock()
    private let monitor: AlertMonitor
    private let ears = Ears()
    private var now = 0
    private var shownRows: [SessionRow]?
    // The fields of each session in the list now, in the order they came.
    private var listed: [(name: String, fields: [String: JSONValue])] = [] {
        didSet { entries = nil }
    }
    // What the parser made of the list, until the list changes.
    private var entries: [AgentEntry]?
    private var withMod: Set<String> = []
    private var names: [String] = []
    private var seq = 0

    @MainActor
    private final class Ears {
        var sounds = 0
        var isFocused = false
    }

    init(_ day: Day, poll: Int) {
        self.day = day
        self.poll = poll
        let ears = ears
        monitor = AlertMonitor(
            notifier: notifier, sound: { ears.sounds += 1 },
            settings: { AlertSettings(notifications: true, redBoxSound: true) }, clock: clock)
        monitor.focused = { ears.isFocused }
    }

    func play() throws -> [Alert] {
        // The lines of the mod by their second: a line can name a later one than its moment.
        var lines: [Int: [(from: String, line: [String: JSONValue])]] = [:]
        for (at, moment) in day.moments {
            for case .object(var line) in moment.sends ?? [] {
                let later = line.removeValue(forKey: "at")?.string
                lines[try later.map(Day.seconds) ?? at, default: []]
                    .append((try #require(moment.from), line))
            }
        }
        let moments = Dictionary(grouping: day.moments, by: \.at)
        let start = try #require(day.moments.first?.at)
        let end = try #require(day.moments.last?.at)
        var alerts: [Alert] = []
        let busy = (start...end).filter { second in
            moments[second] != nil || lines[second] != nil || (second - start) % 30 == 0
                || (second - start) % poll == 0
        }
        now = start
        for second in busy {
            clock.advance(by: .seconds(second - now))
            now = second
            for (_, moment) in moments[second] ?? [] {
                if let window = moment.window { ears.isFocused = window == "front" }
                change(moment.list ?? [:])
            }
            for (from, line) in lines[second] ?? [] {
                try hear(line, from: from)
            }
            if (second - start) % 30 == 0 {
                for name in withMod.sorted() { try hear(["kind": "usage"], from: name) }
            }
            if (second - start) % poll == 0 { try readList() }
            if registry.tick(now: time) { tell() }
            alerts += takeAlerts()
        }
        return alerts
    }

    private var time: Int { Self.midnight + now * 1000 }

    private func id(_ name: String) -> String {
        let index = names.firstIndex(of: name) ?? names.count
        if index == names.count { names.append(name) }
        return "0000000\(index)-0000-4000-8000-000000000000"
    }

    private func change(_ list: [String: JSONValue]) {
        for (name, fields) in list.sorted(by: { $0.key < $1.key }) {
            let index = listed.firstIndex { $0.name == name }
            guard case .object(let new) = fields else {
                if let index { listed.remove(at: index) }
                continue
            }
            if let index {
                listed[index].fields.merge(new) { $1 }
                continue
            }
            let id = id(name)
            let first: [String: JSONValue] = [
                "sessionId": .string(id), "id": .string(String(id.prefix(8))),
                "cwd": .string("/work/\(name)"), "kind": "background", "name": .string(name),
                "pid": .int(1000 + listed.count), "startedAt": .int(Self.midnight),
            ]
            listed.append((name, first.merging(new) { $1 }))
        }
    }

    // A poll: the output of claude agents --json, through its parser.
    private func readList() throws {
        if entries == nil {
            let output = try JSONEncoder().encode(listed.map { JSONValue.object($0.fields) })
            guard case .parsed(let parsed, false) = AgentList(
                output: String(decoding: output, as: UTF8.self))
            else { throw Problem.badList }
            entries = parsed
        }
        registry.applyAgents(entries ?? [], sampledAt: time)
        tell()
    }

    // A line of the mod, through its parser, to the registry as RegistryService gives it.
    private func hear(_ fields: [String: JSONValue], from name: String) throws {
        seq += 1
        let header: [String: JSONValue] = [
            "v": 1, "sid": .string(id(name)), "at": .int(time), "seq": .int(seq),
        ]
        var fields = fields
        // The day only names the agents that run, and the mod says it as well when there are none.
        if ["turn.start", "turn.complete"].contains(fields["kind"]?.string), fields["now"] == nil {
            fields["now"] = ["agents": []]
        }
        let body = try JSONEncoder().encode(JSONValue.object(header.merging(fields) { $1 }))
        switch try #require(LiveEvent(body: body, receivedAt: time), "a bad line: \(fields)") {
        case .state(let event):
            registry.applyEvents([event], now: time)
            if event.name == .sessionStart { withMod.insert(name) }
            if event.name == .sessionEnd { withMod.remove(name) }
        case .usage(let id, let at, let usage): registry.applyUsage(id, usage, at: at)
        case .prompt(let id, let at, let person): registry.applyPrompt(id, person: person, at: at)
        case .doing(let id, let at, let seq, let doing):
            registry.applyDoing(id, doing, at: at, seq: seq, now: time)
        }
        tell()
    }

    // The shell gives the rows to the alert service at each change, once a list came.
    private func tell() {
        guard !listed.isEmpty else { return }
        let rows = registry.rows()
        guard !rows.isEmpty, rows != shownRows else { return }
        shownRows = rows
        monitor.rows(rows)
    }

    private var told = 0

    private func takeAlerts() -> [Alert] {
        defer {
            told = notifier.shown.count
            ears.sounds = 0
        }
        let notes = notifier.shown.dropFirst(told).map { note in
            let name = note.sessionId.flatMap { id in names.first { self.id($0) == id } }
            return Alert(at: now, from: name, what: note.body)
        }
        return notes + (0..<ears.sounds).map { _ in Alert(at: now, from: nil, what: "sound") }
    }

    private enum Problem: Error { case badList }
}
