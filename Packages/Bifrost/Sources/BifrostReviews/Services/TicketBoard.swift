// The ticket board that a ticket proposal edits (docs/behaviour/reviews.md, "Ticket edits"). The
// board is the daily update's, and its two locked jobs live in BifrostDailyUpdate, which Reviews
// can't import, so the rounds reach it through this protocol and BifrostApp joins the two.

// What an apply job did: it wrote the new text, or it found the field changed since the prepare
// job read it and wrote nothing.
package enum TicketWrite: Sendable, Equatable {
    case written, changed
}

// What a prepare job gave.
package enum TicketRead: Sendable, Equatable {
    case texts(TicketTexts)
    // The job failed and the Event log has why, or the caller stopped it.
    case failed
    // The job can't run on this Mac for now, whatever the ticket, and the Event log has why. The
    // edit waits as it is, and a later read tries it again.
    case later
}

// Why the board can't read any ticket for now, for the cards that wait for their texts.
package enum TicketWait: Sendable, Equatable {
    // Claude Code is older than ClaudeVersionCheck.mentionsMinimum.
    case oldVersion
    // Its version couldn't be read.
    case unknownVersion
}

@MainActor
package protocol TicketBoard: AnyObject {
    // The board's name, for the texts that name it, or nil when there's no board.
    var name: String? { get }

    // Why the last prepare or apply job didn't start, or nil once one gets past that check. It's
    // only kept in memory, as every poll finds it again.
    var wait: TicketWait? { get }

    // True when a proposal may edit the field now: there's a board, the field is ticked and it
    // has a write tool that only changes things.
    func canEdit(_ field: TicketField) -> Bool

    // The field's whole text now and with the change made, read with the board's read tools.
    func prepare(key: String, field: TicketField, change: String) async -> TicketRead

    // Write new to the field if it still holds expected. nil: the job failed and the Event log
    // has why, or the caller stopped it.
    func apply(key: String, field: TicketField, expected: String, new: String) async
        -> TicketWrite?
}
