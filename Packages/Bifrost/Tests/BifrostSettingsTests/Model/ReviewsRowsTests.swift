// The labels of the rows of Settings > Reviews and the search of them
// (docs/behaviour/reviews.md, "Settings > Reviews").
import BifrostDailyUpdate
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
        #expect(
            ReviewsSettingsRow.allCases.map(\.rawValue) == [
                "Watch GitHub", "Handle comments on my PRs automatically",
                "Resolve merge conflicts automatically", "Fix failing CI automatically",
                "Sign commits through GitHub", "Add an AI co-author line to commits",
                "Show team requests", "Maximum PR sessions", "Pause time", "GitHub poll interval",
                "Model for request sessions", "Model for review sessions", "Ticket edits",
                "Folders that rounds may read", "Repositories to ignore", "Saved copies",
                "Remove all clones",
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
        #expect(ReviewsRows.writeTools(inventory, source) == writes)
        #expect(ReviewsRows.writeTools(nil, source).isEmpty)
        #expect(ReviewsRows.writeTools(inventory, DailySource()).isEmpty)
        let choices = ReviewsRows.toolChoices(inventory, source, saved: "mcp__board__set_text")
        #expect(choices.map(\.value) == ["", "mcp__board__set_text"] + writes)
        #expect(
            choices.map(\.text) == [
                "No tool", "set_text", "work_items_update_acceptance_criteria",
                "work_items_update",
            ])
        #expect(
            ReviewsRows.toolChoices(inventory, source, saved: writes[1]).map(\.value)
                == [""] + writes)
        #expect(ReviewsRows.toolChoices(nil, DailySource(), saved: nil).map(\.text) == ["No tool"])
    }

    // The approved texts of the row (user, 2026-11-30).
    @Test func theTicketEditsRowHasItsTexts() {
        #expect(ReviewsSettingsRow.ticketEdits.rawValue == "Ticket edits")
        #expect(
            ReviewsRows.ticketEditsHint
                == "Proposals can edit these fields of a ticket on your board.")
        #expect(
            BoardField.allCases.map(ReviewsRows.label)
                == ["Acceptance criteria", "Description", "Title"])
        #expect(ReviewsRows.writeToolLabel == "Write tool")
        #expect(ReviewsRows.noTool == "No tool")
    }

    @Test(arguments: ReviewsSettingsRow.allCases)
    func theSearchFindsEachReviewsRow(_ row: ReviewsSettingsRow) {
        let index = SettingsSearch.index(
            general: [], slash: [], keys: [], live: [], skills: [], shown: [.reviews])
        let hits = SettingsSearch.search(row.rawValue, index)
        let reviews = hits?.first { $0.id == .reviews }
        #expect(reviews?.rows.contains(row.rawValue) == true)
        #expect(row.row.isShown(section: .general, hits: hits))
    }

    // The section is in the index of the panel, so its title finds each of its rows. A word that
    // is only in a hint or a choice finds no row.
    @MainActor
    @Test func theTitleFindsTheWholeSectionAndAHintFindsNothing() {
        let index = SettingsSearch.index(
            general: [], slash: [], keys: [], live: [], skills: [], shown: SettingsModel.built)
        let hits = SettingsSearch.search("reviews", index)
        #expect(hits?.map(\.id) == [.reviews] && hits?.first?.whole == true)
        #expect(SettingsSearch.search("Verified", index) == [])
        #expect(SettingsSearch.search("Opus", index) == [])
    }
}
