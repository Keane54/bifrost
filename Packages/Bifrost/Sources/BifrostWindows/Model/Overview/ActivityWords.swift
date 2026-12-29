// The words for what a session or an agent is doing (docs/behaviour/overview.md, "A row"). The
// Overview, Fixed, the Watchlist and Selected Item all use these, so they can't say different
// things. The user approved the words on 25 December 2026, and "New response" on the 28th. What
// isn't known is left out.
import BifrostSessions

package struct ActivityWords: Sendable, Equatable {
    // The sign before the words, where a view has one.
    package enum Sign: Sendable, Equatable {
        // The turning icon.
        case working
        case waiting, asks, error, finished, interrupted, unknown, parked
    }

    // What comes after the state, in pieces, as only the time turns amber.
    package struct Piece: Sendable, Equatable {
        package enum Style: Sendable { case plain, quiet, amber }

        package var text: String
        package var style: Style

        package init(_ text: String, _ style: Style = .plain) {
            self.text = text
            self.style = style
        }
    }

    package var sign: Sign
    // The state in one or a few words: "Working", "Requires approval".
    package var state: String
    // The colour of the state: red when it asks for something, cyan for a new response.
    package var tone: Tone
    package var rest: [Piece] = []

    // The state where there's room for less: "3 agents".
    package var shortState: String?

    // All of it as one line, for a tooltip or a screen reader.
    package var text: String { state + rest.map(\.text).joined() }

    // From here on it says how long nothing has been heard, and from there on in amber.
    package static let quiet = 10 * 60_000
    package static let long = 30 * 60_000

    // MARK: - A session

    package static func of(_ row: SessionRow, now: Int) -> ActivityWords {
        let activity = row.activity
        let tone = OverviewFormat.stateTone(row)
        // An open prompt is red whatever the box says so far. A session that's done isn't dimmed
        // out of sight.
        let asks = activity.state == .question || activity.state == .approval
        let known: Tone =
            asks ? .red : [.red, .new, .parked].contains(tone) ? tone : .active
        func words(_ sign: Sign, _ state: String, _ rest: [Piece] = []) -> ActivityWords {
            ActivityWords(sign: sign, state: state, tone: known, rest: rest)
        }
        switch activity.state {
        case nil:
            // Only what the session list says.
            guard row.state != .working else { return words(.working, "Working...") }
            return ActivityWords(sign: sign(row), state: state(row), tone: tone)
        case .working:
            guard let heard = activity.lastActivityAt else { return words(.working, "Working...") }
            return words(.working, "Working", doing(activity.tool, heard: heard, now: now))
        case .waitingForAgents:
            // Nothing waits for one that nobody has news of.
            let count = activity.runningAgents.count { $0.state != .inactive }
            guard count > 0 else { return words(.working, "Working...") }
            let agents = "\(count) agent\(count == 1 ? "" : "s")"
            var waits = words(.waiting, "Waiting for \(agents)")
            waits.shortState = agents
            return waits
        case .question:
            guard case .questions(let questions)? = activity.request, questions.count > 1 else {
                return words(.asks, "Question")
            }
            return words(.asks, "\(questions.count) questions")
        case .approval: return words(.asks, "Requires approval")
        case .finished:
            return words(
                .finished, row.group == .newResponse ? SessionGroup.newResponseState : "Idle",
                activity.background.isEmpty ? [] : [Piece(", active background processes", .quiet)])
        case .interrupted: return words(.interrupted, "Interrupted")
        case .error:
            // Red too for a session that ended by itself, which the list has as parked.
            return ActivityWords(sign: .error, state: "Error", tone: .red)
        case .parked: return words(.parked, "Parked")
        }
    }

    private static func sign(_ row: SessionRow) -> Sign {
        switch row.state {
        case .working: .working
        case .needsYou: row.asks ? .asks : .finished
        case .error: .error
        case .idle: .finished
        case .parked: .parked
        }
    }

    private static func state(_ row: SessionRow) -> String {
        switch row.state {
        case .working: "Working"
        // A wait that nobody can name.
        case .needsYou:
            row.asks ? SessionGroup.attention.title : SessionGroup.newResponseState
        case .error: "Error"
        case .idle: "Idle"
        case .parked: "Parked"
        }
    }

    // MARK: - An agent

    package static func of(_ agent: SessionAgent, now: Int) -> ActivityWords {
        switch agent.state {
        case .working:
            return ActivityWords(
                sign: .working, state: "Working", tone: .active,
                rest: doing(agent.tool, heard: agent.lastActivityAt, now: now))
        case .approval:
            return ActivityWords(sign: .asks, state: "Requires approval", tone: .active)
        case .inactive:
            let state = agent.lastActivityAt.map { "Last activity \(ago($0, now))" } ?? "Inactive"
            return ActivityWords(sign: .unknown, state: state, tone: .active)
        case .finished: return ended("Finished", .finished, .active, agent, now)
        case .failed: return ended("Failed", .error, .red, agent, now)
        case .stopped: return ended("Interrupted", .interrupted, .active, agent, now)
        }
    }

    // Its line says when it was last heard, and not what it's doing.
    package static func isInactive(_ agent: SessionAgent, now: Int) -> Bool {
        switch agent.state {
        case .inactive: true
        case .working: agent.tool == nil && agent.lastActivityAt.map { now - $0 >= quiet } ?? false
        case .approval, .finished, .failed, .stopped: false
        }
    }

    private static func ended(
        _ state: String, _ sign: Sign, _ tone: Tone, _ agent: SessionAgent, _ now: Int
    ) -> ActivityWords {
        ActivityWords(
            sign: sign, state: state, tone: tone,
            rest: agent.endedAt.map { [Piece(" " + ago($0, now), .quiet)] } ?? [])
    }

    // MARK: - The parts

    // The tool with its time, or how long ago something was heard when nothing runs.
    private static func doing(_ tool: ToolRun?, heard: Int?, now: Int) -> [Piece] {
        if let tool {
            let time = Piece(length(tool.since, now), isLong(tool.since, now) ? .amber : .quiet)
            return [Piece(", \(tool.text), ", .quiet), time]
        }
        guard let heard, now - heard >= quiet else { return [] }
        let style: Piece.Style = isLong(heard, now) ? .amber : .plain
        return [Piece(", ", .quiet), Piece("last activity \(ago(heard, now))", style)]
    }

    private static func isLong(_ since: Int, _ now: Int) -> Bool { now - since >= long }

    private static func ago(_ since: Int, _ now: Int) -> String {
        let length = length(since, now)
        return length == justNow ? "just now" : "\(length) ago"
    }

    private static let justNow = "now"

    // The time since then, in whole minutes: "now", "34 min", "4 h 11 min", "4 h", "3 d".
    package static func length(_ since: Int, _ now: Int) -> String {
        length(minutes: max(0, now - since) / 60_000)
    }

    package static func length(_ span: Duration) -> String {
        length(minutes: Int(max(span, .zero).components.seconds / 60))
    }

    private static func length(minutes: Int) -> String {
        if minutes < 1 { return justNow }
        if minutes < 60 { return "\(minutes) min" }
        if minutes >= 24 * 60 { return "\(minutes / (24 * 60)) d" }
        let rest = minutes % 60
        return "\(minutes / 60) h" + (rest == 0 ? "" : " \(rest) min")
    }
}
