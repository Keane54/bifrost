// The rows of Settings > Daily update and the rules of the section
// (docs/behaviour/daily-update.md, "Settings > Daily update").
import BifrostDailyUpdate
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostSettings

private let boardTools = [
    "mcp__board__list_items", "mcp__board__get_item", "mcp__board__update_item",
    "mcp__board__work_items_mark_comment_read", "mcp__board__summary",
]

@Suite("the rows of Settings > Daily update")
struct DailyUpdateRowsTests {
    @Test func eachRowHasItsLabelInOrder() {
        expectEqual(
            DailyUpdateRow.allCases.map(\.rawValue),
            [
                "Days", "Draft and first reminder", "Deadline", "Examples of your updates",
                "Format", "Model", "Repositories", "Other email addresses", "Use merged PRs",
                "Ticket source", "Tools the run can use", "You on the board",
                "States that mean finished", "Work areas", "Daily update panel",
            ])
    }

    @Test func aListIsOneField() {
        expectEqual(
            DailyUpdateRows.list(" Done, Released ,, Done;Live "), ["Done", "Released", "Live"])
        #expect(DailyUpdateRows.list("").isEmpty)
    }

    @Test func eachReasonSaysWhatIsWrong() {
        var settings = DailySettings.defaults
        #expect(DailyUpdateRows.reason(settings) == nil)
        settings.deadline = ClockTime(hour: 9, minute: 35)
        expectEqual(DailyUpdateRows.reason(settings), DailyUpdateRows.gapReason)
        settings = .defaults
        settings.days = []
        expectEqual(DailyUpdateRows.reason(settings), "Pick at least one day.")
        settings = .defaults
        settings.format.template = ""
        expectEqual(DailyUpdateRows.reason(settings), DailyUpdateRows.formatReason)
        settings = .defaults
        settings.areas = [WorkArea(id: "a1", name: "")]
        expectEqual(DailyUpdateRows.reason(settings), "Each work area needs a name.")
        settings.areas = [WorkArea(id: "a1", name: String(repeating: "n", count: 61))]
        expectEqual(DailyUpdateRows.reason(settings), DailyUpdateRows.nameReason)
        settings.areas = [
            WorkArea(id: "a1", name: "One", takesRest: true),
            WorkArea(id: "a2", name: "Two", takesRest: true),
        ]
        expectEqual(DailyUpdateRows.reason(settings), DailyUpdateRows.restReason)
    }

    // Every server is a choice, also a Slack server (user decision, 2026-11-18). A server that is
    // not connected shows its status and is off.
    @Test func everyServerIsAChoice() {
        let inventory = MCPInventory(
            servers: [
                MCPServer(name: "board", status: "connected"),
                MCPServer(name: "plugin:slack:slack", status: "connected"),
                MCPServer(name: "claude.ai Claude Docs", status: "needs-auth"),
            ], tools: [])
        let choices = DailyUpdateRows.serverChoices(inventory)
        expectEqual(choices.map(\.name), ["board", "plugin:slack:slack", "claude.ai Claude Docs"])
        expectEqual(choices.map(\.enabled), [true, true, false])
        expectEqual(choices[2].label, "claude.ai Claude Docs (needs sign-in)")
    }

    // A read tool is proposed. A tool with a write word is never ticked and has its note, also
    // with a read word in its name.
    @Test func theToolsHaveTheirNotes() {
        let inventory = MCPInventory(
            servers: [MCPServer(name: "board", status: "connected", tools: boardTools)],
            tools: boardTools)
        let source = DailySource(
            server: "board", tools: ["mcp__board__list_items", "mcp__board__update_item"])
        let rows = DailyUpdateRows.toolRows(inventory, source, proposal: nil)
        expectEqual(
            rows.map(\.name),
            [
                "list_items", "get_item", "update_item", "work_items_mark_comment_read", "summary",
            ])
        expectEqual(rows.map(\.on), [true, false, false, false, false])
        expectEqual(
            rows.map(\.note),
            [
                nil, nil, DailyUpdateRows.neverUsed, DailyUpdateRows.neverUsed,
                DailyUpdateRows.mayChange,
            ])
        // A proposal of the source gives the ticks.
        let proposal = ToolProposalDraft(server: "board", tools: ["mcp__board__get_item"])
        let proposed = DailyUpdateRows.toolRows(inventory, source, proposal: proposal)
        expectEqual(proposed.map(\.on), [false, true, false, false, false])
    }

    // Each example box keeps its ID with its example, also after a remove. A list with another
    // count than the IDs gives new boxes, so no box keeps the text of another example.
    @Test func eachExampleBoxKeepsItsIdentity() {
        let ids = [UUID(), UUID(), UUID()]
        let items = DailyUpdateRows.exampleItems(["a", "b", "c"], ids: ids)
        expectEqual(items.map(\.id), ids.map(\.uuidString))
        expectEqual(items.map(\.index), [0, 1, 2])
        let removed = DailyUpdateRows.exampleItems(["a", "c"], ids: [ids[0], ids[2]])
        expectEqual(removed.map(\.id), [ids[0].uuidString, ids[2].uuidString])
        expectEqual(removed.map(\.index), [0, 1])
        expectEqual(removed.map(\.text), ["a", "c"])
        let other = DailyUpdateRows.exampleItems(["a", "c"], ids: ids)
        #expect(Set(other.map(\.id)).isDisjoint(with: ids.map(\.uuidString)))
    }

    @Test func aNewAreaGetsAFreeName() {
        let areas = [WorkArea(id: "a1", name: "Work area 2")]
        let area = DailyUpdateRows.newArea(after: areas, id: "new")
        expectEqual(area.name, "Work area 3")
        #expect(area.on)
        #expect(!area.takesRest)
    }
}
