// The core of the alert monitor (docs/behaviour/alerts.md): at each update of the rows it finds
// the new boxes (AlertRules), and gives the notifications and the alert sound as effects. The
// alert service (AlertMonitor) gives it the inputs and runs the effects, so a test checks the
// rules with plain values.
import BifrostFoundation

// An effect of an update.
package enum AlertEffect: Sendable, Equatable {
    case notify(AlertNote)
    case playSound
}

package struct AlertMonitorCore: Sendable {
    // The tracks of the last update, or nil before the first update.
    private var tracks: [String: AlertTrack]?
    // The time of the last sound.
    private var lastSound: Duration?
    private var effects: [AlertEffect] = []
    // The sessions whose finished turn gave a notification that nobody answered yet, each with the
    // newest prompt of a person at that time (SessionRow.personPrompt).
    private var unanswered: [String: Int] = [:]
    // The sessions whose box Bifrost can tell about since it started (needs).
    private var known: Set<String> = []

    package init() {}

    // The sessions that need the user, for the notifications that may stay. Call it before the
    // update of the same rows.
    //
    // A session with a box needs the user, unless they dismissed what it asks. So does one whose
    // finished turn gave a notification, until somebody looks at it or sends it a prompt: a
    // background agent that reports back wakes the session, and the box goes, but the end of that
    // turn is quiet, so nothing would come in place of the notification. A prompt or an error of
    // its own, a park and the end of the session end that too. A row that isn't live doesn't know
    // its prompts, and that's no answer.
    //
    // Bifrost doesn't save the boxes, so after a start a session that waits quietly can still have
    // its answer to come: it's unsure until it had a box, worked or parked in this run.
    package mutating func needs(
        _ rows: [SessionRow]
    ) -> (sessions: Set<String>, unsure: Set<String>) {
        var sessions: Set<String> = []
        var unsure: Set<String> = []
        var still: [String: Int] = [:]
        for row in rows {
            let id = row.sessionId
            if let prompt = unanswered[id], row.personPrompt ?? prompt == prompt,
                row.readSince == nil, row.state != .parked, !AlertRules.hasOwnCause(row.alert)
            {
                still[id] = prompt
            }
            if row.alert != .none && !row.isDismissed || still[id] != nil { sessions.insert(id) }
            if row.alert != .none || row.state == .working || row.state == .parked
                || row.status == .busy
            {
                known.insert(id)
            } else if !known.contains(id) {
                unsure.insert(id)
            }
        }
        unanswered = still
        return (sessions, unsure)
    }

    // An update of the rows. now is the time of the update on the clock of the service. The
    // notifications show only with the setting on and with no focus in the window, and never for
    // seen, the session that somebody is looking at in the review window: at most
    // maxNotifications, else one summary. The sound plays only with its setting on, when a
    // requirement's box turns red and for its first prompt or error, at most once each soundGap,
    // also when the window has the focus. A requirement ends when the session works again, and
    // which of its boxes alert is up to AlertRules.newBoxes: a new yellow or escalated box gives a
    // notification only after a prompt of a person, else its escalation gives no notification and
    // no sound.
    package mutating func update(
        _ rows: [SessionRow], now: Duration, notifications: Bool, redBoxSound: Bool,
        focused: Bool, seen: String? = nil
    ) {
        let found = AlertRules.newBoxes(tracks, rows)
        tracks = found.tracks
        let added = found.added.filter { $0.sessionId != seen }
        if notifications, !focused, !added.isEmpty {
            for box in added where !AlertRules.hasOwnCause(box.alert) {
                let row = rows.first { $0.sessionId == box.sessionId }
                unanswered[box.sessionId] = row?.personPrompt
            }
            if added.count <= AlertRules.maxNotifications {
                for box in added { notify(AlertRules.text(box), .box(sessionId: box.sessionId)) }
            } else {
                notify(AlertRules.summary(count: added.count), .boxSummary)
            }
        }
        if redBoxSound, found.soundDue {
            if let lastSound, now - lastSound < AlertRules.soundGap { return }
            lastSound = now
            effects.append(.playSound)
        }
    }

    // The effects since the last call, in order.
    package mutating func takeEffects() -> [AlertEffect] {
        defer { effects = [] }
        return effects
    }

    // A silent notification: the alert sound is the sound of a box.
    private mutating func notify(
        _ text: (title: String, body: String), _ source: AlertNote.Source
    ) {
        effects.append(.notify(AlertNote(title: text.title, body: text.body, source: source)))
    }
}
