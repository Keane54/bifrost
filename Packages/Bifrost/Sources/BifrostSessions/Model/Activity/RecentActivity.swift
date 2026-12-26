// What happened while the Mac slept or its screen was off for 30 minutes or more. It's nil when
// there's nothing to show. It's kept in memory only, so it goes when Bifrost quits.
package struct RecentActivity: Sendable, Equatable {
    package struct Span: Sendable, Equatable {
        package var from: Int
        package var to: Int

        package init(from: Int, to: Int) {
            self.from = from
            self.to = to
        }

        package var length: Duration { .milliseconds(max(0, to - from)) }
    }

    package enum Kind: Sendable, CaseIterable {
        case finished, failed, error, interrupted, question, approval
    }

    package struct Event: Sendable, Equatable, Identifiable {
        package var id: Int
        package var at: Int
        package var kind: Kind
        // The task of the agent it happened to, or nil for the session itself.
        package var agent: String?
        // The question, the error, or the start of the answer.
        package var text: String?

        package init(id: Int, at: Int, kind: Kind, agent: String? = nil, text: String? = nil) {
            self.id = id
            self.at = at
            self.kind = kind
            self.agent = agent
            self.text = text
        }
    }

    // One line of the section: a session with its events, oldest first.
    package struct Session: Sendable, Equatable, Identifiable {
        // The row ID.
        package var id: String
        package var name: String
        package var events: [Event]

        package init(id: String, name: String, events: [Event]) {
            self.id = id
            self.name = name
            self.events = events
        }
    }

    // The whole time away.
    package var away: Span
    // The parts of it in which the Mac slept, oldest first.
    package var asleep: [Span]
    package var sessions: [Session]

    package init(away: Span, asleep: [Span] = [], sessions: [Session]) {
        self.away = away
        self.asleep = asleep
        self.sessions = sessions
    }
}
