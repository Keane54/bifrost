import BifrostFoundation
import Foundation

// What the board says about the user's work: what a ticket is for and how much of it is done. The
// run that reads it writes no draft, and the run that writes the draft reads no board
// (docs/behaviour/daily-update.md, "Repositories").

// One ticket. Its texts are clean already (Scrub).
package struct BoardTicket: Sendable, Equatable {
    package var id: String
    package var title: String
    package var url: String?
    package var isMine: Bool
    package var why: String?
    package var milestone: WorkMilestone?
    package var criteria: WorkProgress?
    package var state: String?
    package var changed: Date?
    package var blockedBy: String?
    // The next step that the ticket or its milestone names.
    package var next: String?
}

// The input file of the run, input.json in its folder.
package struct BoardInput: Sendable, Equatable, Encodable {
    package static let version = 1
    // The most tickets that Bifrost asks for by name.
    package static let maxTickets = 40

    package var you: String
    package var since: Date
    // The tickets that the user's branches and pull requests name, and those of earlier updates
    // that weren't finished.
    package var tickets: [String]
    package var source: DailySource
    // The other connections of the run, as in RunInput.
    package var background: [DailySource] = []

    private enum Key: String, CodingKey {
        case version, you, since, tickets, source, background
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(Self.version, forKey: .version)
        try container.encode(you, forKey: .you)
        try container.encode(InputTime.text(since), forKey: .since)
        try container.encode(tickets, forKey: .tickets)
        try container.encode(source, forKey: .source)
        if !background.isEmpty { try container.encode(background, forKey: .background) }
    }
}

// The check of what the run gave. It read text that anybody on the board can write, so a field that
// isn't known or has another form fails the whole answer, as with the drafts (RunResult).
package enum BoardResult {
    package static let begin = "BIFROST-BOARD-RESULT-BEGIN"
    package static let end = "BIFROST-BOARD-RESULT-END"
    static let maxTickets = 100
    static let maxLeft = 5
    static let maxText = 300

    private static let ticketKeys: Set = [
        "id", "title", "url", "mine", "why", "milestone", "criteria", "state", "changedAt",
        "blockedBy", "next",
    ]

    package static func check(_ output: Data, server: String?) -> Result<[BoardTicket], RunFailure>
    {
        guard let text = RunResult.extract(output, between: begin, and: end),
            let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
            let fields = value.object, fields["version"]?.wholeNumber == BoardInput.version,
            fields.count == 2
        else { return .failure(.badResult) }
        if let failure = fields["failure"] {
            switch failure.string {
            case "no-user": return .failure(.noUser)
            case "tool-denied": return .failure(.toolDenied)
            case "source-unavailable":
                return .failure(.sourceUnavailable(server: server, status: nil))
            default: return .failure(.badResult)
            }
        }
        guard let list = fields["tickets"]?.array, list.count <= maxTickets else {
            return .failure(.badResult)
        }
        var tickets: [BoardTicket] = []
        for item in list {
            guard let ticket = ticket(item), !tickets.contains(where: { $0.id == ticket.id }) else {
                return .failure(.badResult)
            }
            tickets.append(ticket)
        }
        return .success(tickets)
    }

    private struct Bad: Error {}

    private static func ticket(_ value: JSONValue) -> BoardTicket? {
        guard let fields = value.object, Set(fields.keys).isSubset(of: ticketKeys),
            let id = fields["id"]?.string, (1...RunResult.maxID).contains(id.count),
            let title = fields["title"]?.string, title.count <= RunResult.maxTitle,
            case .bool(let mine)? = fields["mine"]
        else { return nil }
        do throws(Bad) {
            let url = try text(fields["url"], max: RunResult.maxURL)
            guard url?.hasPrefix("https://") != false else { return nil }
            let time = try text(fields["changedAt"])
            let changed = time.flatMap(InputTime.date)
            guard time == nil || changed != nil else { return nil }
            return BoardTicket(
                id: id, title: Scrub.title(title), url: url, isMine: mine,
                why: Scrub.note(try text(fields["why"], max: 1000), max: 300),
                milestone: try milestone(fields["milestone"]),
                criteria: try progress(fields["criteria"]),
                state: Scrub.note(try text(fields["state"]), max: RunResult.maxState),
                changed: changed, blockedBy: Scrub.note(try text(fields["blockedBy"]), max: 200),
                next: Scrub.note(try text(fields["next"]), max: 200))
        } catch {
            return nil
        }
    }

    private static func milestone(_ value: JSONValue?) throws(Bad) -> WorkMilestone? {
        guard let value, value != .null else { return nil }
        guard let fields = value.object, let name = Scrub.note(try text(fields["name"])) else {
            throw Bad()
        }
        var parts = fields
        for key in ["name", "why"] { parts[key] = nil }
        return WorkMilestone(
            name: name, why: Scrub.note(try text(fields["why"], max: 1000), max: 200),
            progress: try progress(.object(parts)))
    }

    // done and total come together. A left that's missing means that the board didn't say, and one
    // that's empty while parts are open is a mistake of the run, so it counts as missing as well.
    private static func progress(_ value: JSONValue?) throws(Bad) -> WorkProgress? {
        guard let value, value != .null else { return nil }
        guard let fields = value.object, Set(fields.keys).isSubset(of: ["done", "total", "left"])
        else { throw Bad() }
        guard let done = fields["done"]?.wholeNumber, let total = fields["total"]?.wholeNumber
        else {
            guard fields.values.allSatisfy({ $0 == .null }) else { throw Bad() }
            return nil
        }
        guard total > 0, (0...total).contains(done) else { throw Bad() }
        var left: [String]?
        if let value = fields["left"], value != .null {
            guard let list = value.array else { throw Bad() }
            var texts: [String] = []
            for item in list {
                guard let text = item.string, text.count <= 1000 else { throw Bad() }
                if let clean = Scrub.note(text, max: maxText) { texts.append(clean) }
            }
            left = Array(texts.prefix(maxLeft))
        }
        if done == total { left = [] } else if left?.isEmpty == true { left = nil }
        return WorkProgress(done: done, total: total, left: left)
    }

    // null reads as missing. A value that isn't a text fails the answer.
    private static func text(_ value: JSONValue?, max: Int = maxText) throws(Bad) -> String? {
        guard let value, value != .null else { return nil }
        guard let text = value.string, text.count <= max else { throw Bad() }
        return text.trimmed().isEmpty ? nil : text
    }
}
