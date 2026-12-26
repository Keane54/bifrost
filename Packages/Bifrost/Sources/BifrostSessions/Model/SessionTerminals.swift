import Foundation

// Which terminal app shows each session (docs/behaviour/registry.md). The app of an external
// session comes from its process, and the one of an owned session from the "claude attach" client
// that shows it. SessionRegistry keeps this and passes in its sessions.
struct SessionTerminals {
    // The terminal app of each PID of an external row, and the PIDs of external rows that have
    // no terminal app.
    private var apps: [pid_t: TerminalApp] = [:]
    private var noApp: Set<pid_t> = []
    // The terminal app of each owned row that a "claude attach" client in a terminal shows, by
    // row ID, from the last scan of the attach clients.
    private var attachApps: [String: TerminalApp] = [:]
    // The owned rows that an attach client has open, with or without an app.
    private var attached: Set<String> = []

    // An owned row as the argument of claude attach can name it: by the start of any of its IDs,
    // or by its Claude Code name.
    struct Owned {
        var rowId: String
        var ids: [String]
        var name: String?
    }

    // Merge the terminal apps of a read by PID. Remove the PIDs that no external row has.
    mutating func apply(_ read: TerminalApps, external pids: Set<pid_t>) {
        apps.merge(read.apps) { _, new in new }
        noApp.subtract(read.apps.keys)
        for pid in read.noApp { apps[pid] = nil }
        noApp.formUnion(read.noApp)
        apps = apps.filter { pids.contains($0.key) }
        noApp.formIntersection(pids)
    }

    // True when a read has already said whether this process has a terminal app.
    func knows(_ pid: pid_t) -> Bool { apps[pid] != nil || noApp.contains(pid) }

    // Apply a scan of the "claude attach" clients. Each owned row gets the app of its newest
    // client that has an app: the client with the latest start time, and with the higher PID
    // when two start at the same time. The newest client is the window that the user opened
    // last. A client with no app (tmux, ssh) gives no app, so an older client in a terminal
    // app still shows, but the row still counts as open in a terminal. A client whose argument
    // matches no owned row, or more than one, does not count. True when a row changed.
    mutating func apply(_ clients: [AttachClient], owned: [Owned]) -> Bool {
        var newest: [String: AttachClient] = [:]
        var open: Set<String> = []
        for client in clients {
            guard let rowId = Self.attachRow(client.argument, owned) else { continue }
            open.insert(rowId)
            guard client.app != nil else { continue }
            if let best = newest[rowId], (best.started, best.pid) >= (client.started, client.pid) {
                continue
            }
            newest[rowId] = client
        }
        let apps = newest.compactMapValues(\.app)
        guard apps != attachApps || open != attached else { return false }
        attachApps = apps
        attached = open
        return true
    }

    // The owned row that the argument of claude attach names, as Claude Code reads it: the start
    // of an ID matches the short ID and each session ID of a row (the row ID, the current ID and
    // the original ID of the job), and a name matches the Claude Code name of a row. Claude Code
    // refuses an argument that matches more than one session, so such an argument gives no row.
    private static func attachRow(_ argument: AttachArgument, _ owned: [Owned]) -> String? {
        let matches = owned.filter { row in
            switch argument {
            case .idStart(let start): row.ids.contains { $0.hasPrefix(start) }
            case .name(let name): row.name == name
            }
        }
        return matches.count == 1 ? matches.first?.rowId : nil
    }

    // The terminal app of a session: for an external session, the app of its process; for an
    // owned session that is not parked, the app of its newest attach client in a terminal.
    func app(of s: Session) -> TerminalApp? {
        switch s.kind {
        case .external: s.pid.flatMap { apps[$0] }
        case .owned: s.machine.state == .parked ? nil : attachApps[s.sessionId]
        }
    }

    // True when an attach client has this owned row open.
    func isAttached(_ rowId: String) -> Bool { attached.contains(rowId) }
}
