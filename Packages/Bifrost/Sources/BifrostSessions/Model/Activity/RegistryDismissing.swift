// Dismissing what a session asks for (docs/behaviour/alerts.md, "Dismissing"). It answers nothing:
// the box of the session stays, and only the views and the alerts leave it alone. When it isn't
// certain that something is what was dismissed, it shows again, as a question that shows twice is
// better than one that nobody sees. It's in memory only, so after a restart everything shows.

struct Dismissal {
    enum Subject {
        // The question or approval that a tool waits for.
        case prompt
        // A question in ordinary words, at the end of a response.
        case question
        case error
    }

    var subject: Subject
    var at: Int
    // The fewest calls and questions that were undecided since then, and the one they're about.
    var undecided = 0
    var request: SessionRequest?
    var waitingFor: String?

    // True when the mod says that something else waits now. One that got its answer lowers the
    // number, so the next one counts as new.
    fileprivate func isNews(_ doing: LiveDoing) -> Bool {
        if doing.undecided != undecided { return doing.undecided > undecided }
        return undecided > 0 && !Self.isSame(doing.request, request)
    }

    // The name of an agent can come later than its request.
    private static func isSame(_ one: SessionRequest?, _ other: SessionRequest?) -> Bool {
        if case .approval(let one, _) = one, case .approval(let other, _) = other {
            return one == other
        }
        return one == other
    }
}

extension SessionRegistry {
    // Dismiss the question, the approval or the error of a session. False when it has none.
    package mutating func dismiss(_ rowId: String, at: Int) -> Bool {
        guard let s = sessions[rowId], row(s).attentionAction == .dismiss else { return false }
        var dismissal = Dismissal(subject: .error, at: at)
        if row(s).asks {
            let doing = doings[currentOf(rowId)]?.doing
            dismissal.subject = s.machine.isPromptBox ? .prompt : .question
            dismissal.undecided = doing?.undecided ?? 0
            dismissal.request = doing?.request
            dismissal.waitingFor = s.waitingFor
        }
        sessions[rowId]?.dismissed = dismissal
        return true
    }

    // Take that back. False when the session went on since, so there's nothing to take back.
    package mutating func restore(_ rowId: String) -> Bool {
        guard sessions[rowId]?.dismissed != nil else { return false }
        sessions[rowId]?.dismissed = nil
        return true
    }

    // Call it when the box of a row changed from old, or when the session began to work. A prompt
    // that the mod still calls undecided stays dismissed, as the session's own turn can end, or go
    // on, while one of its agents waits. Nothing else outlives its box.
    mutating func keepDismissal(_ rowId: String, from old: MachineState.Box) {
        guard let s = sessions[rowId], let dismissal = s.dismissed else { return }
        if s.machine.box.alert == old.alert, s.machine.state != .working { return }
        if dismissal.subject == .prompt, hasUndecided(rowId) {
            switch s.machine.box {
            case .none, .yellow, .red(.prompt, _, _), .red(.escalated, _, _): return
            case .red(.question, _, _), .red(.error, _, _): break
            }
        }
        sessions[rowId]?.dismissed = nil
    }

    // A line of the mod, against the prompt that was dismissed.
    mutating func checkDismissal(_ rowId: String, _ doing: LiveDoing, at: Int) {
        guard let dismissal = sessions[rowId]?.dismissed, dismissal.subject == .prompt else {
            return
        }
        if dismissal.isNews(doing) { return showAgain(rowId, at: at) }
        sessions[rowId]?.dismissed?.undecided = doing.undecided
        sessions[rowId]?.dismissed?.request = doing.request
    }

    // The same for an event. A notification only reminds of a prompt that's open already.
    mutating func checkDismissal(_ rowId: String, _ ev: HookEvent) {
        guard let dismissal = sessions[rowId]?.dismissed, ev.at > dismissal.at else { return }
        switch (dismissal.subject, ev.name) {
        case (.prompt, .permissionRequest), (.error, .stopFailure): showAgain(rowId, at: ev.at)
        case (.prompt, .preToolUse) where ev.toolName == "AskUserQuestion":
            showAgain(rowId, at: ev.at)
        default: break
        }
    }

    // And for the session list, which only has a few words for what a session waits for.
    mutating func checkDismissal(_ rowId: String, waitingFor: String?, sampledAt: Int) {
        guard let dismissal = sessions[rowId]?.dismissed, dismissal.subject == .prompt,
            sampledAt > dismissal.at, let waitingFor, !waitingFor.isEmpty
        else { return }
        if let old = dismissal.waitingFor, old != waitingFor {
            return showAgain(rowId, at: sampledAt)
        }
        sessions[rowId]?.dismissed?.waitingFor = waitingFor
    }

    // Something new waits in the box of what was dismissed. The box gets the time of the new one,
    // so its age is right and it gives an alert of its own.
    private mutating func showAgain(_ rowId: String, at: Int) {
        guard let s = sessions[rowId], let dismissal = s.dismissed else { return }
        sessions[rowId]?.dismissed = nil
        if case .red(let reason, _, _) = s.machine.box {
            sessions[rowId]?.machine.box = .red(
                reason, since: max(at, dismissal.at), confirmed: false)
        }
    }

    // MARK: - Read and unread

    // Somebody looked at the session, or marked its new response as read. False when it has none.
    package mutating func markSeen(_ rowId: String, at: Int) -> Bool {
        guard let machine = sessions[rowId]?.machine, let since = machine.box.since else {
            return false
        }
        let next = machine.looked(at: at, hasAgents: hasAgents(rowId))
        guard next != machine else { return false }
        setMachine(rowId, next)
        sessions[rowId]?.look = Session.Look(at: at, since: since)
        return true
    }

    // Make the response of an idle session new again, with the age it had. It asks for nothing, so
    // it gives no alert and its box never turns red. False when it has no response.
    package mutating func markUnread(_ rowId: String) -> Bool {
        guard let s = sessions[rowId], row(s).attentionAction == .markUnread else { return false }
        let since = s.look?.since ?? row(s).activity.since ?? row(s).lastActivity
        // Not through setMachine, which would tell the recent activity of a second end.
        sessions[rowId]?.machine = MachineState(
            .needsYou, box: .yellow(since: since, confirmed: true),
            lastMessage: s.machine.lastMessage)
        sessions[rowId]?.look = nil
        sessions[rowId]?.isMarkedUnread = true
        return true
    }
}
