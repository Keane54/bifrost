import BifrostDailyUpdate
import BifrostFoundation
import BifrostReviews
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostApp

// The board of the ticket proposals (docs/behaviour/reviews.md, "Ticket edits"): BoardTickets
// joins Reviews and the daily update's ticket jobs. The jobs here fail before any claude runs, so
// no test starts a process or reaches a board.

private let criteriaTool = "mcp__board__work_items_update_acceptance_criteria"

// The board "board" with the acceptance criteria ticked and its write tool picked.
private func boardSettings() -> DailySettings {
    var settings = DailySettings.defaults
    settings.source = DailySource(server: "board", tools: ["mcp__board__work_items_get"])
    settings.ticketEdits = TicketEdits(fields: [.criteria], tools: [.criteria: criteriaTool])
    return settings
}

@MainActor
private final class BoardFixture {
    let folder: TemporaryFolder
    var settings = boardSettings()
    let lines = Recorder<String>()
    let claude = FakeRunner(ExecResult(.exited(1)))
    private(set) var board: BoardTickets!

    // layout: the Daily update folder of the jobs, by default one in the temporary folder.
    init(layout: DailyLayout? = nil) throws {
        let folder = try TemporaryFolder()
        self.folder = folder
        let runner = TicketJobRunner(
            claude: claude.claude(),
            layout: layout ?? DailyLayout(folder: folder.url.appending(path: "daily-update")),
            clock: ManualClock())
        let lines = lines
        board = BoardTickets(
            runner: runner, settings: { [unowned self] in self.settings },
            eventLine: { lines.record($0) })
    }

    func end() {
        folder.remove()
    }
}

@MainActor
@Suite("the board of the ticket proposals", .testTimeLimit)
struct BoardTicketsTests {
    // A proposal may edit a field only with a board, the field ticked and a write tool picked for
    // it. A tool with delete or remove in its name counts as none, even when a hand-edited
    // settings file names it, since an edit only ever changes a field.
    @Test func canEditNeedsABoardTheTickAndTheTool() throws {
        let f = try BoardFixture()
        defer { f.end() }
        #expect(f.board.canEdit(.criteria))
        #expect(f.board.name == "board")
        #expect(!f.board.canEdit(.description) && !f.board.canEdit(.title))
        // A tool for a field that isn't ticked doesn't count.
        f.settings.ticketEdits.tools[.title] = "mcp__board__work_items_update"
        #expect(!f.board.canEdit(.title))
        f.settings.ticketEdits.fields.insert(.title)
        #expect(f.board.canEdit(.title))
        // A ticked field with no tool can't be edited.
        f.settings.ticketEdits.fields.insert(.description)
        #expect(!f.board.canEdit(.description))
        for tool in [
            "mcp__board__work_items_delete", "mcp__board__removeLabel",
            "mcp__board__update_or_REMOVE_item", "mcp__board__bulkDelete_fields",
        ] {
            f.settings.ticketEdits.tools[.criteria] = tool
            #expect(!f.board.canEdit(.criteria), "\(tool)")
        }
        // Only the name after the board's prefix counts.
        f.settings.source.server = "remove-board"
        f.settings.ticketEdits.tools[.criteria] = "mcp__remove-board__work_items_update"
        #expect(f.board.canEdit(.criteria))
        // No board, no edits.
        f.settings.source = DailySource()
        #expect(f.board.name == nil)
        #expect(TicketField.allCases.allSatisfy { !f.board.canEdit($0) })
    }

    @Test func eachFieldMapsToItsBoardField() {
        #expect(TicketField.allCases.map(BoardTickets.boardField) == BoardField.allCases)
        for field in TicketField.allCases {
            #expect(BoardTickets.boardField(field).rawValue == field.rawValue)
        }
    }

    // A job that fails gives nil and one line in the Event log, with the job's reason after the
    // line that names the ticket. Both jobs here fail before the probe, so nothing runs.
    @Test func aFailedJobWritesItsReasonToTheEventLog() async throws {
        let blocker = try TemporaryFolder()
        defer { blocker.remove() }
        // The Daily update folder can't be made under a file.
        let file = blocker.url.appending(path: "a-file")
        try Data().write(to: file)
        let f = try BoardFixture(layout: DailyLayout(folder: file.appending(path: "daily-update")))
        defer { f.end() }
        let texts = await f.board.prepare(
            key: "PTF-0808", field: .criteria, change: "Leave Dependabot PRs out of the rule.")
        #expect(texts == nil)
        let write = await f.board.apply(
            key: "PTF-0808", field: .description, expected: "Given a PR", new: "Given a PR.")
        #expect(write == nil)
        #expect(
            f.lines.values == [
                "Reviews: Bifrost couldn't read PTF-0808 from board. Bifrost couldn't prepare "
                    + "the run.",
                "Reviews: Bifrost couldn't update PTF-0808. The board has no tool to read or "
                    + "update that field, check its tools in Settings > Reviews > Ticket edits.",
            ])
        #expect(f.claude.commands.isEmpty)
    }

    // The user switches the field off while a prepare waits for its turn: the job reads the
    // settings at its turn and stops with no tool or no board, and that's no failure of the board,
    // so the Event log gets no line. Nothing runs either way.
    @Test func aFieldSwitchedOffWhileThePrepareWaitsLogsNothing() async throws {
        let f = try BoardFixture()
        defer { f.end() }
        let change = "Leave Dependabot PRs out of the rule."
        f.settings.ticketEdits.fields.remove(.criteria)
        #expect(await f.board.prepare(key: "PTF-0808", field: .criteria, change: change) == nil)
        f.settings = boardSettings()
        f.settings.ticketEdits.tools[.criteria] = nil
        #expect(await f.board.prepare(key: "PTF-0808", field: .criteria, change: change) == nil)
        f.settings = boardSettings()
        f.settings.source = DailySource()
        #expect(await f.board.prepare(key: "PTF-0808", field: .criteria, change: change) == nil)
        #expect(f.lines.values.isEmpty && f.claude.commands.isEmpty)
    }
}
