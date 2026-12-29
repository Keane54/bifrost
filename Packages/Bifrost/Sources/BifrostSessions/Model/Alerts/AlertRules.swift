// The rules of the box alerts (docs/behaviour/alerts.md): the boxes of the rows that are new
// since the last update, and the text of the notification of a box. The mark of a row is its
// SessionAlert. A session that needs you gives one alert until it works again, plus one for the
// first prompt or error, and a change of the time or the cause of its box gives none. A new
// yellow or escalated box gives an alert only after a prompt of a person (SessionRow
// personPrompt).

// What the alert service remembers of one session between two updates.
package struct AlertTrack: Sendable, Equatable {
    // True from the first box of a requirement until the session works again.
    package var needsYou = false
    // True when the requirement has had its sound, or its red box was there at the start.
    package var soundSpent = false
    // True when the requirement has had the alert of a prompt or an error, or such a box was
    // there at the start.
    package var causeSpent = false
    // The last busy sample of the row that the service saw.
    package var busyAt: Int?
    // True when the session list showed the session busy at the last update, so a busy run counts
    // as work only once, at its start.
    package var busy: Bool
    // The newest prompt of a person (SessionRow.personPrompt) that a yellow box of the session
    // used. 0 when no yellow box used a prompt.
    package var promptUsed: Int
    // The same for a turn that ended while the session's agents or commands worked on. That end
    // shows, as it may ask something, but the prompt still has its real end to come.
    package var promptPaused = 0
    // True when the requirement started with a quiet yellow box (a yellow box with no prompt of a
    // person before it) and had no prompt or error since. The escalation of that box gives no
    // alert.
    package var quiet: Bool
    // The time of the box that somebody dismissed, while it's dismissed.
    package var dismissed: Int?

    package init(
        needsYou: Bool = false, soundSpent: Bool = false, causeSpent: Bool = false,
        busyAt: Int? = nil, busy: Bool = false, promptUsed: Int = 0, quiet: Bool = false
    ) {
        self.needsYou = needsYou
        self.soundSpent = soundSpent
        self.causeSpent = causeSpent
        self.busyAt = busyAt
        self.busy = busy
        self.promptUsed = promptUsed
        self.quiet = quiet
    }
}

// A box that is new since the last update of the rows.
package struct NewBox: Sendable, Equatable {
    package var sessionId: String
    package var name: String
    package var alert: SessionAlert
    package var state: SessionState
    // What the session waits for, as far as that's known.
    package var activity: SessionActivity.State?

    package init(
        sessionId: String, name: String, alert: SessionAlert, state: SessionState,
        activity: SessionActivity.State? = nil
    ) {
        self.sessionId = sessionId
        self.name = name
        self.alert = alert
        self.state = state
        self.activity = activity
    }
}

package enum AlertRules {
    // Show at most this many notifications for one update. More new boxes give one summary.
    package static let maxNotifications = 3
    // The least time between two alert sounds.
    package static let soundGap = Duration.seconds(2)

    // Find the boxes that are new since previous, in the order of the rows. A requirement starts
    // when the row gets a box and ends only when the session works again. Until then a box that
    // clears, comes back, changes its time or changes its cause is the same requirement. A yellow
    // or escalated box that starts a requirement is new only after a prompt of a person
    // (prompted). Else the requirement is quiet, and the escalation of its yellow box gives no
    // notification and no sound. The sound is due once for each requirement when its box turns
    // red. A red box with its own cause (a prompt or an error) is new, with its own sound, the
    // first time one shows in a requirement, also after a yellow box that notified or escalated,
    // as a background agent can stop at a permission prompt after the turn ended. A nil previous
    // is the first update after the start: it only records the tracks, and a red box of that
    // update has its sound spent. A session that is not in the rows loses its track.
    package static func newBoxes(
        _ previous: [String: AlertTrack]?, _ rows: [SessionRow]
    ) -> (tracks: [String: AlertTrack], added: [NewBox], soundDue: Bool) {
        var tracks: [String: AlertTrack] = [:]
        var added: [NewBox] = []
        var soundDue = false
        for row in rows {
            var track = previous?[row.sessionId] ?? AlertTrack()
            // What's new after a dismissal has a box with another time. The same one is back when
            // somebody took the dismissal back.
            let isNew =
                !row.isDismissed && track.dismissed != nil && track.dismissed != row.alert.since
            if works(row, track) || isNew {
                track.needsYou = false
                track.soundSpent = false
                track.causeSpent = false
                track.quiet = false
            }
            track.busyAt = row.lastBusyAt
            track.busy = row.status == .busy
            track.dismissed = row.isDismissed ? row.alert.since : nil
            // Nobody has to be told about a response that they marked as unread themselves.
            if row.isMarkedUnread {
                track.needsYou = true
                track.quiet = true
            }
            defer { tracks[row.sessionId] = track }
            guard row.alert != .none, !row.isDismissed, !row.isMarkedUnread else { continue }
            let isRed = if case .red = row.alert { true } else { false }
            let ownCause = hasOwnCause(row.alert)
            if previous == nil {
                track.needsYou = true
                track.soundSpent = track.soundSpent || isRed
                track.causeSpent = track.causeSpent || ownCause
                if !isRed { track.quiet = !prompted(row, &track) }
                continue
            }
            let box = NewBox(
                sessionId: row.sessionId, name: row.name, alert: row.alert, state: row.state,
                activity: row.activity.state)
            if ownCause {
                if !track.causeSpent {
                    track.causeSpent = true
                    track.soundSpent = true
                    track.quiet = false
                    added.append(box)
                    soundDue = true
                }
            } else if !track.needsYou {
                // An escalated box has no cause of its own, so it follows the yellow rule.
                if prompted(row, &track) { added.append(box) } else { track.quiet = true }
            }
            track.needsYou = true
            if isRed, !track.soundSpent, !track.quiet {
                track.soundSpent = true
                soundDue = true
            }
        }
        return (tracks, added, soundDue)
    }

    // True for the red box of a prompt or an error. An escalated box comes from a yellow one.
    static func hasOwnCause(_ alert: SessionAlert) -> Bool {
        switch alert {
        case .none, .yellow, .red(.escalated, _): false
        case .red: true
        }
    }

    // True when a yellow or escalated box that starts a requirement gives an alert. The person
    // sent the session a prompt after the prompt that the last such box used, or the row has no
    // prompt lines (Live details is off, or its mod is older), as before the prompt lines. The box
    // uses the prompts before it, also when the window has the focus or the notifications are
    // off. A red box with its own cause uses no prompt. A turn that ends while its agents work on
    // tells once and leaves the prompt for the end after the last agent, so fifteen agents that
    // report back one by one make two notifications and not fifteen. The same goes for a command
    // in the background, which wakes the session when it ends.
    private static func prompted(_ row: SessionRow, _ track: inout AlertTrack) -> Bool {
        guard let prompt = row.personPrompt else { return true }
        if row.activity.state == .waitingForAgents || !row.activity.background.isEmpty {
            defer { track.promptPaused = max(track.promptPaused, prompt) }
            return prompt > max(track.promptUsed, track.promptPaused)
        }
        defer { track.promptUsed = max(track.promptUsed, prompt) }
        return prompt > track.promptUsed
    }

    // True when the row shows work. A live row works only in the working state, which the mod's
    // turn start and the main agent's tool lines give, and so does a busy sample once a sample has
    // confirmed the box. The list's busy status doesn't count for it by itself, as the list keeps
    // a session busy while its background agents or tasks run, long after its turn ended. A row
    // that isn't live also works when a busy run starts: the list shows it busy, or the registry
    // saw a busy sample, after an update that didn't show it busy. A box can stay on the row
    // through a long run, and counting every poll would end its requirement each time.
    private static func works(_ row: SessionRow, _ track: AlertTrack) -> Bool {
        if row.state == .working { return true }
        if row.live || track.busy { return false }
        if row.status == .busy { return true }
        guard let busyAt = row.lastBusyAt else { return false }
        return busyAt != track.busyAt
    }

    // The text of the notification of one box. It says what the session waits for in the words of
    // its row, and never the question itself, as anybody can read a notification.
    package static func text(_ box: NewBox) -> (title: String, body: String) {
        if box.state == .error { return (box.name, "Error") }
        switch (box.activity, box.alert) {
        case (.question, _): return (box.name, "Question")
        case (.approval, _): return (box.name, "Requires approval")
        case (_, .yellow), (_, .red(.escalated, _)):
            return (box.name, SessionGroup.newResponseState)
        default: return (box.name, SessionGroup.attention.title)
        }
    }

    // The text of the one notification for more than maxNotifications new boxes.
    package static func summary(count: Int) -> (title: String, body: String) {
        ("Bifrost", "\(count) sessions need attention")
    }
}
