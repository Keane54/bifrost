import BifrostDailyUpdate
import BifrostReviews

// The ticket board of Reviews (docs/behaviour/reviews.md, "Ticket edits"): the daily update's
// board, reached through its two locked jobs (TicketJobRunner). Reviews can't import the daily
// update, so it asks through TicketBoard and this joins the two. The runner reads the Daily update
// settings when a job's turn comes, which can be minutes after the call, so a board or tool the
// user switched off while it waited is never used. A job that fails gives nil and one line in the
// Event log with the job's reason. A stop isn't a failure of the board, so it writes no line, and
// nor is a prepare whose field the user switched off while it waited.
@MainActor
package final class BoardTickets: TicketBoard {
    private let runner: TicketJobRunner
    private let settings: @MainActor () -> DailySettings
    private let eventLine: @MainActor (String) -> Void

    // settings gives the Daily update settings of now, and eventLine adds a line to the Event
    // log.
    package init(
        runner: TicketJobRunner, settings: @escaping @MainActor () -> DailySettings,
        eventLine: @escaping @MainActor (String) -> Void
    ) {
        self.runner = runner
        self.settings = settings
        self.eventLine = eventLine
    }

    package var name: String? { settings().source.server }

    // A board, the field ticked and a write tool that doesn't delete or remove things
    // (DailySettings.writeTool(for:)), the same check the apply job makes.
    package func canEdit(_ field: TicketField) -> Bool {
        settings().writeTool(for: Self.boardField(field)) != nil
    }

    package func prepare(key: String, field: TicketField, change: String) async -> TicketTexts? {
        // The board the rounds asked for, for the line, also when the user removes it while the
        // job waits.
        let named = name
        do throws(TicketJobFailure) {
            let texts = try await runner.prepare(
                settings, key: key, field: Self.boardField(field), change: change)
            return TicketTexts(current: texts.current, new: texts.new)
        } catch {
            // A field the user switched off (unticked, no tool or no board) while the job waited
            // isn't a failure: the rounds leave the edit for a later read (RequestRounds
            // .prepareTicketsNow), so there's nothing to log. Switched off and back on before
            // the job ends, it's marked prepareFailed and isn't read again by itself, which is
            // rare enough to accept.
            if error != .stopped, canEdit(field) {
                // The rounds only ask while there's a board, so the fallback is for safety.
                let board = named ?? "the board"
                eventLine("Reviews: Bifrost couldn't read \(key) from \(board). \(error.message)")
            }
            return nil
        }
    }

    package func apply(key: String, field: TicketField, expected: String, new: String) async
        -> TicketWrite?
    {
        do throws(TicketJobFailure) {
            switch try await runner.apply(
                settings, key: key, field: Self.boardField(field), expected: expected, new: new)
            {
            case .written: return .written
            case .changed: return .changed
            }
        } catch {
            if error != .stopped {
                eventLine("Reviews: Bifrost couldn't update \(key). \(error.message)")
            }
            return nil
        }
    }

    // The board's field for a field of a proposal: the same three, one for one.
    package static func boardField(_ field: TicketField) -> BoardField {
        switch field {
        case .criteria: .criteria
        case .description: .description
        case .title: .title
        }
    }
}
