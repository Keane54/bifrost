// Which fields of a ticket a proposal may edit on the board, and the board's write tool for each
// (docs/behaviour/reviews.md, "Ticket edits"). The user ticks the fields and picks the tools in
// Settings > Pull requests, and the values live in the Daily update block next to the board they
// use.

// A field of a ticket that a proposal may edit. Nothing else on a ticket is ever editable.
package enum BoardField: String, CaseIterable, Sendable, Codable {
    case criteria, description, title
}

// The ticked fields and the write tool picked for each field, by its full name. File:
// {"fields": ["criteria", "description"], "tools": {"criteria": "mcp__<server>__<tool>"}}.
package struct TicketEdits: Sendable, Equatable, Codable {
    package var fields: Set<BoardField>
    package var tools: [BoardField: String]

    // The acceptance criteria and the description are ticked, the title isn't, and no field has
    // a tool until the user picks one (user decision, 2026-11-27).
    package static let defaults = TicketEdits(fields: [.criteria, .description], tools: [:])

    package init(fields: Set<BoardField>, tools: [BoardField: String]) {
        self.fields = fields
        self.tools = tools
    }

    // The write tool of a field that's ticked and has one, else nil. A job and Reviews use
    // DailySettings.writeTool(for:), which also leaves out a tool that removes things.
    package func tool(for field: BoardField) -> String? {
        fields.contains(field) ? tools[field] : nil
    }

    // True when a tool's name, after the board's prefix, holds "delete" or "remove" in any case.
    // An edit only ever changes a field, so the picker never offers such a tool and a saved one
    // counts as no tool, even when a hand-edited settings file names it.
    package static func removes(_ tool: String, prefix: String) -> Bool {
        let name = (tool.hasPrefix(prefix) ? tool.dropFirst(prefix.count) : tool[...]).lowercased()
        return name.contains("delete") || name.contains("remove")
    }

    private enum Key: String, CodingKey {
        case fields, tools
    }

    // The strict read of the file's form. The settings block reads its own copy leniently
    // (DailySettings), so this one refuses anything it doesn't know.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        fields = Set(try container.decode([BoardField].self, forKey: .fields))
        var tools: [BoardField: String] = [:]
        for (name, tool) in try container.decode([String: String].self, forKey: .tools) {
            guard let field = BoardField(rawValue: name) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .tools, in: container, debugDescription: "Not a field of a ticket.")
            }
            tools[field] = tool
        }
        self.tools = tools
    }

    // The fields go in the order of BoardField, so a save always writes the same list.
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(BoardField.allCases.filter(fields.contains), forKey: .fields)
        let names = Dictionary(uniqueKeysWithValues: tools.map { ($0.key.rawValue, $0.value) })
        try container.encode(names, forKey: .tools)
    }
}

extension DailySettings {
    // The write tool of a field, on the connection for the ticket changes: nil with no board, when
    // the field isn't ticked or has no tool, or when the tool deletes or removes things
    // (TicketEdits.removes). Building a job and the Reviews check of what a proposal can edit both
    // go through this.
    package func writeTool(for field: BoardField) -> String? {
        guard let server = changesServer, let tool = ticketEdits.tool(for: field),
            !TicketEdits.removes(tool, prefix: DailySource.toolPrefix(of: server))
        else { return nil }
        return tool
    }
}
