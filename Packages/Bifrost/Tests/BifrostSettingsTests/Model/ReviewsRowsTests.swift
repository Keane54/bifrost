// The labels of the rows of Settings > Pull requests
// (docs/behaviour/reviews.md, "Settings > Pull requests").
import BifrostDailyUpdate
import BifrostTestSupport
import Testing

@testable import BifrostSettings

@Suite("the Reviews rows")
struct ReviewsRowsTests {
    // The labels of the Electron app, in the order of its Reviews section, with the two settings
    // of this app for merge conflicts and failing CI after the automatic comment handling, and
    // its AI co-author setting after Sign commits through GitHub, and the folders that rounds may
    // read before the ignore list. A change of a label is a change
    // that the user sees.
    @Test func eachReviewsRowHasItsExactLabel() {
        expectEqual(
            ReviewsSettingsRow.allCases.map(\.rawValue),
            [
                "Watch GitHub", "Open Reviews in PR Workspace",
                "Address comments on my PRs automatically",
                "Resolve merge conflicts automatically",
                "Push resolved merges automatically", "Fix failed checks automatically",
                "Sign commits through GitHub", "Add an AI co-author line to commits",
                "Show team requests", "Maximum PR sessions", "Snooze time", "GitHub poll interval",
                "Model for request sessions", "Model for review sessions", "Ticket edits",
                "Folders Huginn can read", "Repositories to ignore", "Git identity",
                "Saved copies", "Remove all copies",
            ])
    }

    // The Ticket edits row offers the board's tools that have a write word, each by its name
    // after the server's prefix, with "No tool" first and a saved tool the last read didn't list.
    // An edit only ever changes a field, so a tool with "delete" or "remove" in its name is never
    // offered.
    @Test func theWriteToolsAreTheSourcesToolsWithAWriteWord() {
        let reads = ["mcp__board__work_items_get", "mcp__board__work_items_list"]
        let writes = [
            "mcp__board__work_items_update_acceptance_criteria", "mcp__board__work_items_update",
        ]
        let never = [
            "mcp__board__work_items_delete", "mcp__board__removeLabel",
            "mcp__board__work_items_bulkDelete", "mcp__board__update_or_REMOVE_item",
        ]
        let inventory = MCPInventory(
            servers: [
                MCPServer(name: "board", status: "connected", tools: reads + writes + never),
                MCPServer(name: "other", status: "connected", tools: ["mcp__other__update_item"]),
            ], tools: reads + writes + never + ["mcp__other__update_item"])
        let source = DailySource(server: "board", tools: reads)
        expectEqual(ReviewsRows.writeTools(inventory, source), writes)
        #expect(ReviewsRows.writeTools(nil, source).isEmpty)
        #expect(ReviewsRows.writeTools(inventory, DailySource()).isEmpty)
        let choices = ReviewsRows.toolChoices(inventory, source, saved: "mcp__board__set_text")
        expectEqual(choices.map(\.value), ["", "mcp__board__set_text"] + writes)
        expectEqual(
            choices.map(\.text),
            [
                "No tool", "set_text", "work_items_update_acceptance_criteria",
                "work_items_update",
            ])
        expectEqual(
            ReviewsRows.toolChoices(inventory, source, saved: writes[1]).map(\.value),
            [""] + writes)
        expectEqual(
            ReviewsRows.toolChoices(nil, DailySource(), saved: nil).map(\.text), ["No tool"])
    }

    // The approved texts of the row (user, 2026-11-30).
    @Test func theTicketEditsRowHasItsTexts() {
        expectEqual(ReviewsSettingsRow.ticketEdits.rawValue, "Ticket edits")
        expectEqual(
            ReviewsRows.ticketEditsHint,
            "Proposals can edit these fields of a ticket on your board.")
        expectEqual(
            BoardField.allCases.map(ReviewsRows.label),
            ["Acceptance criteria", "Description", "Title"])
        expectEqual(ReviewsRows.writeToolLabel, "Write tool")
        expectEqual(ReviewsRows.noTool, "No tool")
    }
}
