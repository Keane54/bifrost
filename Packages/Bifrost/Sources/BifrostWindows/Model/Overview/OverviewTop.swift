// What stands above the rows of an Overview, as plain values (docs/behaviour/overview.md, "Above
// the table"): what needs the user, and what happened while they were away. Every Overview shows
// the same, whatever its tab filters. OverviewTopItems turns it into the lines that are drawn.
import BifrostSessions

// A place the selection can be in an Overview. A line above the table about a session selects that
// session too, so Selected Item and the session keys act on it from there as well.
package enum OverviewSpot: Hashable, Sendable {
    // The New session start that waits for the user to trust its folder.
    case trust
    case ask(String)
    case pulls
    case recent
    case recentSession(String)
    case row(String)

    // The row ID of the session it's about, or nil.
    package var session: String? {
        switch self {
        case .ask(let id), .recentSession(let id), .row(let id): id
        case .trust, .pulls, .recent: nil
        }
    }
}

// How many pull requests need the user, by what they need.
package struct PullsWaiting: Sendable, Equatable {
    package var toReview: Int
    package var failedChecks: Int

    package init(toReview: Int, failedChecks: Int) {
        self.toReview = toReview
        self.failedChecks = failedChecks
    }

    // "2 to review, 1 with failed checks", or nil when none needs them.
    package var text: String? {
        let parts = [
            toReview > 0 ? "\(toReview) to review" : nil,
            failedChecks > 0 ? "\(failedChecks) with failed checks" : nil,
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

package struct OverviewTop: Sendable, Equatable {
    // A session that waits for an answer or an approval, or a New session start that waits for the
    // user to trust its folder.
    package struct Ask: Sendable, Equatable {
        package enum Body: Sendable, Equatable {
            case questions([SessionQuestion])
            // What it wants to use: the label over it, and the command, file or tool.
            case call(label: String, text: String)
        }

        package var id: String
        package var name: String
        package var project: String
        // The task of the agent that asks, when it isn't the session itself.
        package var agent: String?
        package var since: Int?
        // nil when only the wait is known, or when more than one call is undecided.
        package var body: Body?

        // False for a session in a terminal that Bifrost doesn't know, as nothing could open it.
        package var canOpen: Bool
        package var isStart = false

        package var spot: OverviewSpot { isStart ? .trust : .ask(id) }

        package var button: String {
            if case .questions = body { "Open and answer" } else { "Open" }
        }
    }

    package var asks: [Ask] = []
    package var pulls: String?
    package var recent: RecentActivity?

    package init() {}

    // A start that waits for trust comes first, as the user has just made it, and there's only ever
    // one. Of the sessions, the one that has waited longest comes first, so a new one never pushes
    // another down.
    package init(
        rows: [SessionRow], starting: [StartingSession] = [], pulls: PullsWaiting? = nil,
        recent: RecentActivity? = nil
    ) {
        let start = starting.lazy.compactMap(Ask.init).first
        asks = (start.map { [$0] } ?? [])
            + rows.enumerated().compactMap { place, row in Ask(row).map { (place, $0) } }
            .sorted { ($0.1.since ?? .max, $0.0) < ($1.1.since ?? .max, $1.0) }.map(\.1)
        self.pulls = pulls?.text
        self.recent = recent.flatMap { $0.withoutLastQuestions }
    }

    // The number in brackets after "Requires attention".
    package var count: Int { asks.count + (pulls == nil ? 0 : 1) }

    // The lines that can be selected, from top to bottom.
    package var spots: [OverviewSpot] {
        asks.map(\.spot) + (pulls == nil ? [] : [.pulls])
            + (recent.map { [.recent] + $0.sessions.map { .recentSession($0.id) } } ?? [])
    }

    // One stop of the keys for the next alert, with what puts it where it is. So the keys can go on
    // from one that isn't there any more.
    package struct Alert: Sendable, Equatable {
        package var spot: OverviewSpot
        // False for a session in a terminal that Bifrost doesn't know.
        package var canOpen: Bool
        fileprivate var rank: Int
        fileprivate var since: Int
        // The place of its row in the session list, for two of the same moment.
        fileprivate var place: Int

        package func comes(after other: Alert) -> Bool {
            (rank, since, place) > (other.rank, other.since, other.place)
        }
    }

    // What the keys for the next alert go through: what needs the user, then the errors, then the
    // other boxes, a red one before a yellow one and the oldest first.
    package func alerts(rows: [SessionRow]) -> [Alert] {
        func rank(_ alert: SessionAlert) -> Int? {
            switch alert {
            case .none: nil
            case .red(.error, _): 2
            case .red: 3
            case .yellow: 4
            }
        }
        var alerts = rows.enumerated().compactMap { place, row -> Alert? in
            let id = row.sessionId
            if let ask = asks.first(where: { $0.spot == .ask(id) }) {
                return Alert(
                    spot: .ask(id), canOpen: ask.canOpen, rank: 0, since: ask.since ?? .max,
                    place: place)
            }
            return rank(row.alert).map {
                Alert(
                    spot: .row(id), canOpen: row.canOpen, rank: $0, since: row.alert.since ?? 0,
                    place: place)
            }
        }
        if asks.contains(where: \.isStart) {
            alerts.append(
                Alert(spot: .trust, canOpen: true, rank: 0, since: .min, place: 0))
        }
        if pulls != nil {
            alerts.append(Alert(spot: .pulls, canOpen: true, rank: 1, since: 0, place: 0))
        }
        return alerts.sorted { $1.comes(after: $0) }
    }
}

extension SessionRow {
    // True when Bifrost has a chat for the session, or knows the terminal it runs in.
    package var canOpen: Bool {
        kind == .external ? terminalApp?.isEmpty == false : isOwnedAndNotParked
    }

    // True while the session waits for an answer or an approval.
    package var asks: Bool {
        switch activity.state {
        case .question, .approval: true
        case nil: alert.blocksPrompt
        default: false
        }
    }
}

extension RecentActivity {
    // A question or approval that nothing came after is either still open, and up in Requires
    // attention, or answered since. So it isn't said here. nil when that leaves nothing.
    fileprivate var withoutLastQuestions: RecentActivity? {
        var recent = self
        recent.sessions = sessions.compactMap { session in
            var session = session
            while let last = session.events.last, last.kind == .question || last.kind == .approval {
                session.events.removeLast()
            }
            return session.events.isEmpty ? nil : session
        }
        return recent.sessions.isEmpty ? nil : recent
    }
}

extension OverviewTop.Ask {
    // nil for a start that waits for nobody.
    fileprivate init?(_ start: StartingSession) {
        guard let folder = start.refused else { return nil }
        id = "start"
        name = start.name
        project = OverviewFormat.projectName(start.cwd)
        body = .call(label: StartingSession.trustText, text: folder.path)
        canOpen = true
        isStart = true
    }

    // nil for a session that asks nothing.
    fileprivate init?(_ row: SessionRow) {
        guard row.asks else { return nil }
        let activity = row.activity
        id = row.sessionId
        name = row.name
        project = OverviewFormat.projectName(row.cwd)
        since = activity.since ?? row.alert.since
        canOpen = row.canOpen
        switch activity.request {
        case .questions(let questions) where !questions.isEmpty: body = .questions(questions)
        case .approval(let subject, let agent):
            self.agent = agent
            body =
                switch subject {
                case .command(let command): .call(label: "Command", text: command)
                case .file(let path): .call(label: "File", text: path)
                case .tool(let tool): .call(label: "Tool", text: tool)
                }
        case .several, .questions, nil: break
        }
    }
}
