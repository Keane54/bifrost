import BifrostSessions

// The glyph of the row icon: the Bifrost mark of an owned row, the terminal of an external row,
// and the parked glyph of a parked row.
package enum IconKind: String, Sendable {
    case owned, external, parked
}

// The app that shows a session to the user. The row icon shows the icon of this app.
package enum SessionHolder: Sendable, Equatable {
    // A chat window of Bifrost attaches the session.
    case bifrost
    // A terminal app shows the session: an external session runs in it, or a "claude attach"
    // client of an owned session runs in it (SessionRegistry.terminalOf).
    case terminal(TerminalApp)
}

// The rules of the icon of a session.
package enum SessionIconRules {
    // The app that shows the row, or nil. A parked row has no app. A chat window of Bifrost
    // comes before a terminal app: Bifrost knows its own attach for sure, with no process read,
    // and the chat is in the window of the Overview, one click away. When the chat ends, the
    // row shows its terminal app again. An owned row that no chat and no terminal app shows is
    // still a session of the background service that Bifrost runs, so it shows Bifrost too (user
    // decision, 2026-11-19).
    package static func holder(_ row: SessionRow, inChat: Bool, terminal: TerminalApp?)
        -> SessionHolder?
    {
        guard row.state != .parked else { return nil }
        if inChat { return .bifrost }
        if let terminal { return .terminal(terminal) }
        return row.kind == .owned ? .bifrost : nil
    }

    package static func iconKind(_ row: SessionRow) -> IconKind {
        if row.state == .parked { return .parked }
        switch row.kind {
        case .owned: return .owned
        case .external: return .external
        }
    }
}
