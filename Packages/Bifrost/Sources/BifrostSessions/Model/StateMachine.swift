// The state machine of one session. Each function gives a new value and changes nothing.

package struct MachineState: Sendable, Equatable {
    // The alert box of a session. since is the time of the box. confirmed is true after a status
    // sample confirmed the box. A status sample clears only a confirmed box
    // (docs/behaviour/registry.md, "States and alert boxes"). Only a red box has a reason.
    package enum Box: Sendable, Equatable {
        case none
        case yellow(since: Int, confirmed: Bool)
        case red(SessionBoxReason, since: Int, confirmed: Bool)
    }

    package var state: SessionState
    package var box: Box
    package var lastMessage: String?

    package init(_ state: SessionState, box: Box = .none, lastMessage: String? = nil) {
        self.state = state
        self.box = box
        self.lastMessage = lastMessage
    }

    package static let initial = MachineState(.idle)

    // An idle sample counts only when it starts more than this time after the red box. An older
    // poll can finish after the prompt and report an idle that is no longer true.
    package static let statusGrace = Duration.seconds(1)
}

extension MachineState.Box {
    // The box as the row shows it.
    package var alert: SessionAlert {
        switch self {
        case .none: .none
        case .yellow(let since, _): .yellow(since: since)
        case .red(let reason, let since, _): .red(reason, since: since)
        }
    }

    package var since: Int? {
        switch self {
        case .none: nil
        case .yellow(let since, _), .red(_, let since, _): since
        }
    }

    var confirmed: Bool {
        switch self {
        case .none: false
        case .yellow(_, let confirmed), .red(_, _, let confirmed): confirmed
        }
    }

    // The same box with the confirmed flag.
    func confirming() -> Self {
        switch self {
        case .none: .none
        case .yellow(let since, _): .yellow(since: since, confirmed: true)
        case .red(let reason, let since, _): .red(reason, since: since, confirmed: true)
        }
    }
}


// One sample of the session list for one session. prevStatus is what the sample before this one
// said about the turn (ofTurn): nil for a new session. live is true when the mod sent a line for
// the session recently.
package struct StatusSample: Sendable, Equatable {
    package var status: AgentStatus
    package var waitingFor: String?
    package var sampledAt: Int
    package var prevStatus: AgentStatus?
    package var live: Bool
    // How the job is doing, or nil when that isn't known or isn't about this turn yet.
    package var job: AgentJobState?
    // The turn ended on a question in ordinary words.
    package var asks: Bool
    // The list only says busy because a command that somebody left running does.
    package var isAtRest: Bool

    package init(
        _ status: AgentStatus, at sampledAt: Int, waitingFor: String? = nil,
        prevStatus: AgentStatus? = nil, live: Bool = false, job: AgentJobState? = nil,
        asks: Bool = false, isAtRest: Bool = false
    ) {
        self.status = status
        self.waitingFor = waitingFor
        self.sampledAt = sampledAt
        self.prevStatus = prevStatus
        self.live = live
        self.job = job
        self.asks = asks
        self.isAtRest = isAtRest
    }
}

extension AgentStatus {
    // What the status says about the turn, once the state of the job has had its say. The list
    // stays busy while a command that somebody left running runs on after the turn, and it can be
    // idle for a moment between an agent's end and the turn that this wakes.
    package func ofTurn(_ job: AgentJobState?) -> AgentStatus {
        switch (self, job) {
        case (.busy, .done), (.busy, .blocked): .idle
        case (.idle, .working): .busy
        default: self
        }
    }
}

extension MachineState {
    // The state with no box. The last message stays.
    private func withoutBox(_ state: SessionState) -> MachineState {
        MachineState(state, lastMessage: lastMessage)
    }

    // The state with a new box. The last message stays.
    private func with(_ state: SessionState, _ box: Box) -> MachineState {
        MachineState(state, box: box, lastMessage: lastMessage)
    }

    var isPromptBox: Bool {
        if case .red(.prompt, _, _) = box { true } else { false }
    }

    // A repeated prompt event keeps the box, its time and its confirmed flag. A box from a hook
    // event is not confirmed.
    private func promptBox(at: Int) -> MachineState {
        isPromptBox ? self : with(.needsYou, .red(.prompt, since: at, confirmed: false))
    }

    // Apply one state event of the mod.
    package func onHookEvent(_ ev: HookEvent) -> MachineState {
        // A parked session leaves the parked state only on SessionStart. For a session that runs,
        // SessionStart changes nothing (D7): the mod sends it again at each reload.
        if state == .parked { return ev.name == .sessionStart ? withoutBox(.idle) : self }
        switch ev.name {
        case .userPromptSubmit, .postToolUse:
            return withoutBox(.working)
        case .preToolUse:
            return ev.toolName == "AskUserQuestion" ? promptBox(at: ev.at) : self
        case .permissionRequest:
            return promptBox(at: ev.at)
        case .notification:
            return ev.notificationType == "permission_prompt" ? promptBox(at: ev.at) : self
        case .stop:
            var next = with(.needsYou, .yellow(since: ev.at, confirmed: false))
            if let message = ev.lastAssistantMessage { next.lastMessage = message }
            return next
        case .turnAborted:
            // The user stopped the turn. This needs no alert (D6). Keep the partial answer.
            var next = withoutBox(.idle)
            if let message = ev.lastAssistantMessage { next.lastMessage = message }
            return next
        case .stopFailure:
            // The mod can send the same error two times. A repeated error keeps the box.
            if case .red(.error, _, _) = box { return self }
            return with(.error, .red(.error, since: ev.at, confirmed: false))
        case .sessionEnd:
            return withoutBox(.parked)
        case .sessionStart:
            return self
        }
    }

    // Apply one sample of the session list: first the M1 rules, then the poll yellow box (O3)
    // for a session with no mod. An idle sample after busy or waiting with no box means that the
    // turn ended. The sample confirms this box.
    package func onStatus(_ sample: StatusSample) -> MachineState {
        let next = statusRules(sample)
        if sample.asks { return next.asking(at: sample.sampledAt) }
        // A question that's over with no turn seen: one went by between two samples.
        let turnEnded =
            sample.status.ofTurn(sample.job) == .idle
            && (sample.prevStatus == .busy || sample.prevStatus == .waiting || isQuestionBox)
        guard turnEnded, next.box == .none, next.state != .parked, !sample.live else { return next }
        return next.with(.needsYou, .yellow(since: sample.sampledAt, confirmed: true))
    }

    private var isQuestionBox: Bool {
        if case .red(.question, _, _) = box { true } else { false }
    }

    // The box of a question in ordinary words. It takes the place of the box of the same turn's
    // end, with its time. An open prompt and an error say more, so they stay.
    private func asking(at: Int) -> MachineState {
        if state == .parked { return self }
        switch box {
        case .none:
            return with(.needsYou, .red(.question, since: at, confirmed: true))
        case .yellow(let since, _), .red(.escalated, let since, _):
            // The sample is from before the end of the turn.
            if at <= since { return self }
            return with(.needsYou, .red(.question, since: since, confirmed: true))
        case .red: return self
        }
    }

    // A sample confirms the current box, and clears a box only after a sample confirmed it.
    // Claude Code can report busy while the Stop hooks run.
    private func statusRules(_ sample: StatusSample) -> MachineState {
        if state == .parked { return self }
        // A sample that is not newer than the box comes from a poll that started before it.
        if let since = box.since, sample.sampledAt <= since { return self }
        switch sample.status {
        case .busy:
            // On a live row the mod's tool line or turn start ends a prompt. The list can show the
            // session busy while its background agents run and the prompt is still open, and
            // clearing it here would let the next waiting sample make it again as a new box.
            if sample.live, isPromptBox { return self }
            if sample.status.ofTurn(sample.job) == .idle { return idleRules(sample) }
            // The box stays as it is, unconfirmed, or a mod that goes quiet would take it along.
            if sample.isAtRest { return state == .working ? withoutBox(.idle) : self }
            return box == .none || box.confirmed ? withoutBox(.working) : self
        case .waiting:
            guard let waitingFor = sample.waitingFor, !waitingFor.isEmpty else { return self }
            if isPromptBox { return with(state, box.confirming()) }
            return with(.needsYou, .red(.prompt, since: sample.sampledAt, confirmed: true))
        case .idle:
            return idleRules(sample)
        case .unknown:
            return self
        }
    }

    // Nothing runs in the turn. While the job says working, that's only a moment in the middle.
    private func idleRules(_ sample: StatusSample) -> MachineState {
        let rest: SessionState = sample.job == .working ? .working : .idle
        switch box {
        case .red(.prompt, let since, let confirmed):
            let late = Duration.milliseconds(sample.sampledAt - since) > Self.statusGrace
            return confirmed && late ? withoutBox(rest) : self
        case .red(.question, _, _):
            return sample.job == nil || sample.job == .blocked ? self : withoutBox(rest)
        case .yellow, .red:
            return with(state, box.confirming())
        case .none:
            return state == .working ? withoutBox(rest) : self
        }
    }

    // A yellow box changes to red after the escalation time, which counts from the box, or from
    // start when that came later (SessionRegistry.escalatesFrom). The confirmed flag stays. An
    // escalation time of 0 or less stops the escalation.
    package func onTick(now: Int, escalation: Duration, from start: Int = .min) -> MachineState {
        guard case .yellow(let since, let confirmed) = box, escalation > .zero,
            Duration.milliseconds(now - max(since, start)) >= escalation
        else { return self }
        return with(state, .red(.escalated, since: now, confirmed: confirmed))
    }

    // Somebody looked at the session, which is all that a finished turn asks for, so its box goes.
    // Any other box needs an answer, and one that's newer than the look wasn't seen.
    package func looked(at: Int, hasAgents: Bool) -> MachineState {
        guard box.alert.goesWithALook, let since = box.since, since <= at else { return self }
        return withoutBox(hasAgents ? .working : .idle)
    }

    package func parked() -> MachineState { withoutBox(.parked) }

    // The mod says that nothing waits any more. An agent's prompt needs this, as only the main
    // agent's own tool line ends a prompt.
    package func promptEnded(isBusy: Bool) -> MachineState {
        isPromptBox ? withoutBox(isBusy ? .working : .idle) : self
    }

    // A PR session gets no box for the end of a turn, as its round looks after that
    // (docs/behaviour/registry.md, "States and alert boxes"). A yellow box and the box of a
    // question in ordinary words become no box with the state idle. The last message stays.
    package func withoutTurnEnd() -> MachineState {
        switch box {
        case .yellow, .red(.question, _, _): withoutBox(.idle)
        case .none, .red: self
        }
    }
}
