// The ticket board that a ticket proposal edits (docs/behaviour/reviews.md, "Ticket edits"). The
// board is the daily update's, and its two locked jobs live in BifrostDailyUpdate, which Reviews
// can't import, so the rounds reach it through this protocol and BifrostApp joins the two.

// What an apply job did, by the record of its steps and by its word: the field has the new
// text, it had changed since the prepare job read it and nothing was written, or something may
// have been written that Bifrost couldn't confirm.
package enum TicketWrite: Sendable, Equatable {
    case written, changed
    case doubtful
}

// What a prepare job gave.
package enum TicketRead: Sendable, Equatable {
    case texts(TicketTexts)
    // The job failed and the Event log has why, or the caller stopped it.
    case failed
    // The field's text is too long to edit from here, so another read wouldn't help.
    case tooLong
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

    // The field's whole text now and with the change made, read with the board's read tools. pr is
    // the PR the edit is for, which the Event log names.
    func prepare(_ pr: PRKey, key: String, field: TicketField, change: String) async -> TicketRead

    // Write new to the field if it still holds expected. nil: the job failed with nothing written
    // as far as Bifrost can see, and the Event log has why, or the caller stopped it.
    func apply(_ pr: PRKey, key: String, field: TicketField, expected: String, new: String) async
        -> TicketWrite?
}
