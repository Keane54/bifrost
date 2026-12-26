// The labels of the rows of Settings > Pull requests (docs/behaviour/reviews.md, "Settings > Pull
// requests"). This list is the one source of the labels: each row shows its label, and the search
// finds a row by it, as well as by the hint and the other words in SettingsRowText.
import BifrostDailyUpdate

// The rows of Settings > Pull requests, in the order of the rows in the section. The raw value is
// the label of the row.
package enum ReviewsSettingsRow: String, Sendable, CaseIterable {
    case watch = "Watch GitHub"
    // It has the name of the window in it (ReviewWindowText.name).
    case button = "Open Reviews in PR Workspace"
    case autoFix = "Address comments on my PRs automatically"
    case resolveConflicts = "Resolve merge conflicts automatically"
    case pushMerges = "Push resolved merges automatically"
    case fixCI = "Fix failed checks automatically"
    case signedCommits = "Sign commits through GitHub"
    case aiCoAuthor = "Add an AI co-author line to commits"
    case teamRequests = "Show team requests"
    case maxSessions = "Maximum PR sessions"
    case pauseTime = "Snooze time"
    case pollInterval = "GitHub poll interval"
    case requestModel = "Model for request sessions"
    case reviewModel = "Model for review sessions"
    case ticketEdits = "Ticket edits"
    case folders = "Folders Huginn can read"
    case ignore = "Repositories to ignore"
    case identity = "Git identity"
    case savedCopies = "Saved copies"
    case removeClones = "Remove all copies"

    // The row of the save tracker. The search finds the row by its label.
    package var row: SettingsRowID { SettingsRowID(.reviews, rawValue) }
}

// The texts and the rules of the Ticket edits row (docs/behaviour/reviews.md, "Ticket edits").
// The row edits the ticketEdits of the Daily update block, since the tools belong to its board.
package enum ReviewsRows {
    package static let ticketEditsHint =
        "Proposals can edit these fields of a ticket on your board."
    package static let writeToolLabel = "Write tool"
    package static let noTool = "No tool"

    package static func label(_ field: BoardField) -> String {
        switch field {
        case .criteria: "Acceptance criteria"
        case .description: "Description"
        case .title: "Title"
        }
    }

    // The tools of the board in the last read of the servers whose names have a write word, in
    // the order of the read. None before a read, or with no board. A tool whose name holds
    // "delete" or "remove" is never offered (TicketEdits.removes), since an edit only ever
    // changes a field, and the jobs and Reviews refuse a saved one the same way.
    package static func writeTools(_ inventory: MCPInventory?, _ source: DailySource) -> [String] {
        guard let server = source.server, let board = inventory?.server(named: server) else {
            return []
        }
        return board.tools.filter { tool in
            ToolProposal.hasWriteWord(tool, prefix: board.prefix)
                && !TicketEdits.removes(tool, prefix: board.prefix)
        }
    }

    // The choices of a field's picker: "No tool" (the value ""), then the saved tool when the last
    // read doesn't list it, then each write tool, each by its name after the board's prefix.
    package static func toolChoices(
        _ inventory: MCPInventory?, _ source: DailySource, saved: String?
    ) -> [RowChoice<String>] {
        var tools = writeTools(inventory, source)
        if let saved, !tools.contains(saved) { tools.insert(saved, at: 0) }
        let prefix = source.server.map(DailySource.toolPrefix(of:)) ?? ""
        return [RowChoice("", noTool)]
            + tools.map { tool in
                let short = !prefix.isEmpty && tool.hasPrefix(prefix)
                return RowChoice(tool, short ? String(tool.dropFirst(prefix.count)) : tool)
            }
    }
}
