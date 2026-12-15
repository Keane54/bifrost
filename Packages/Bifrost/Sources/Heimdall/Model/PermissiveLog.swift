// The Event log lines of a Permissive module's reads and links. A module that refreshes a channel
// every few seconds would flood the log with a line a read, so each module, part and target gets
// one line a minute at most (user decision 10, 2026-12-09), and a line names what was read but
// never holds any of it.
//
// A thread's ts and a user's id are whatever the module asks for, so a thread or a user lookup
// gets one line a minute for each module whatever it names, and a module can't fill the log by
// asking for a new one each time. A thread's line names the channel of the first one in that
// minute, and a user lookup's names no one (user decision, 2026-12-10).

// What a Permissive line is about.
package enum PermissivePart: Sendable, Hashable {
    case history, thread, channels, user, linkOpened, linkAsked, linkRefused, slackLink

    // The line, after the module's id, for its target: a channel id or a link's host, and
    // nothing for the channel list or a user lookup.
    func line(_ target: String) -> String {
        switch self {
        case .history: "read Slack channel \(target)."
        case .thread: "read a Slack thread in \(target)."
        case .channels: "listed its Slack channels."
        case .user: "looked up Slack users."
        case .linkOpened: "opened a link to \(target)."
        case .linkAsked: "asked to open a link to \(target)."
        case .linkRefused: "a link to \(target) wasn't opened, as it held what looks like a secret."
        case .slackLink: "opened a Slack message in \(target)."
        }
    }

    // False for the parts whose target the module picks with no bound, so their minute goes by
    // module and part alone.
    var keysByTarget: Bool {
        switch self {
        case .thread, .user: false
        case .history, .channels, .linkOpened, .linkAsked, .linkRefused, .slackLink: true
        }
    }
}

package struct PermissiveLog: Sendable {
    // The least time between two lines of the same module, part and target.
    package static let every = Duration.seconds(60)

    private struct Key: Hashable, Sendable {
        let module: String
        let part: PermissivePart
        let target: String
    }

    // When each key last had a line, kept for a minute.
    private var last: [Key: Duration] = [:]

    package init() {}

    // The line for this read or link at this time on the owner's clock, or nil when the same
    // module, part and target had one less than a minute ago.
    package mutating func line(
        module: String, part: PermissivePart, target: String, at time: Duration
    ) -> String? {
        let key = Key(module: module, part: part, target: part.keysByTarget ? target : "")
        if let previous = last[key], time - previous < Self.every { return nil }
        last = last.filter { time - $0.value < Self.every }
        last[key] = time
        return "\(module): \(part.line(target))"
    }
}
