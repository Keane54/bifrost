import Foundation

// What the registry makes of the lines that say what a session does: the state of a row with its
// facts (SessionActivity), and the events of the recent activity.

// The newest doing line of a session.
struct DoingLine: Sendable {
    var doing: LiveDoing
    var at: Int
    var seq: Int?
}

extension SessionRegistry {
    static let endedUnexpectedly = "Session ended unexpectedly."

    // Apply what a session does now. A line that's older than the last one changes nothing.
    package mutating func applyDoing(
        _ sessionId: String, _ doing: LiveDoing, at: Int, seq: Int? = nil, now: Int
    ) {
        hear(sessionId, at: at, now: now)
        keepDoing(sessionId, doing, at: at, seq: seq)
    }

    mutating func keepDoing(_ sessionId: String, _ new: LiveDoing, at: Int, seq: Int?) {
        let old = doings[sessionId]
        if let old {
            if at < old.at { return }
            if at == old.at, let seq, let last = old.seq, seq <= last { return }
        }
        doings[sessionId] = DoingLine(doing: new, at: at, seq: seq)
        guard let rowId = rowId(hearing: sessionId), let s = sessions[rowId] else { return }
        noteAgents(rowId, from: old?.doing, to: new)
        // A state event or a box that came later has the last word.
        if let last = s.lastEventAt, at < last { return }
        if let since = s.machine.box.since, at < since { return }
        if new.status == .waiting {
            let prompt = HookEvent(
                .notification, sessionId, at: at, notificationType: "permission_prompt")
            setMachine(rowId, s.machine.onHookEvent(prompt))
        } else if let status = new.status, new.undecided == 0 {
            // Going back to busy isn't enough: with two prompts open, one can still wait.
            setMachine(rowId, s.machine.promptEnded(isBusy: status == .busy))
        }
    }

    // True when the mod has said since the sample that nothing waits, so a poll that started
    // before the answer can't bring the prompt back.
    func isAnswered(_ rowId: String, since sampledAt: Int) -> Bool {
        guard let line = doingLine(rowId), let status = line.doing.status else { return false }
        return line.at >= sampledAt && status != .waiting && line.doing.undecided == 0
    }

    // True when a row has the box of a prompt and the mod's newest line still has a call that
    // nobody has decided. Without a status in its lines the mod can't say when the prompt ends, so
    // then the main agent's own work has to.
    func hasOpenPrompt(_ rowId: String) -> Bool {
        guard sessions[rowId]?.machine.isPromptBox == true, let doing = doingLine(rowId)?.doing
        else { return false }
        return doing.status != nil && doing.undecided > 0
    }

    // The start of the turn that runs, as far as the mod of a live row says.
    func turnNow(_ rowId: String) -> Int? { doingLine(rowId)?.doing.turn }

    // The newest line of a row that is live.
    private func doingLine(_ rowId: String) -> DoingLine? {
        liveOf(rowId) ? doings[currentOf(rowId)] : nil
    }

    // MARK: - The state of a row

    func activityOf(_ s: Session) -> SessionActivity {
        var activity = SessionActivity()
        if s.machine.state == .parked {
            activity.state = .parked
            activity.since = s.parkedAt
            if let lost = s.lost, lost.isConfirmed {
                activity.state = .error
                activity.since = lost.at
                activity.problem = Self.endedUnexpectedly
            }
            return activity
        }
        let isLive = liveOf(s.sessionId)
        let doing = doingLine(s.sessionId)?.doing
        activity.lastActivityAt = doing?.seen
        activity.agents = doing.map(agents) ?? []
        if isLive { activity.lastResponse = s.lastResponse }
        switch s.machine.box {
        case .red(.error, let since, _):
            activity.state = .error
            activity.since = since
            activity.problem = isLive ? s.problem : nil
        case .red(.prompt, let since, _):
            activity.state = waiting(s, doing)
            activity.since = since
            activity.request = doing?.request
        case .red(.question, let since, _):
            activity.state = .question
            activity.since = since
            activity.background = doing?.background ?? []
            // An answer says last what it wants to know.
            activity.request = ActivityText.ending(
                activity.lastResponse, max: ActivityText.questionMax
            ).map { .questions([SessionQuestion($0)]) }
        case .none, .yellow, .red(.escalated, _, _):
            settle(&activity, s, doing, isLive: isLive)
        }
        return activity
    }

    // The state of a session that waits for no answer.
    private func settle(
        _ activity: inout SessionActivity, _ s: Session, _ doing: LiveDoing?, isLive: Bool
    ) {
        let hasAgents = Self.hasAgents(doing)
        if s.machine.state == .working, doing?.turn != nil || !hasAgents {
            activity.state = .working
            activity.since = doing?.turn
            activity.tool = doing?.tool
            return
        }
        let end = doing?.end ?? (isLive ? s.end : nil)
        activity.since = end?.at ?? s.machine.box.since
        if hasAgents {
            activity.state = .waitingForAgents
        } else if end?.isInterrupted == true {
            activity.state = .interrupted
        } else if end?.isError == true {
            activity.state = .error
            activity.problem = s.problem
        } else if end != nil || s.machine.box != .none {
            activity.state = .finished
            activity.background = doing?.background ?? []
        }
    }

    // A session with working agents is never idle, so idle means that an end got lost.
    private static func hasAgents(_ doing: LiveDoing?) -> Bool {
        doing?.hasWorkingAgents == true && doing?.status != .idle
    }

    // When the session began to wait for the user alone, for the escalation of its box: the end of
    // its last agent, as far as the mod told one. nil while an agent works, as nobody has to
    // answer before it's done. One that nobody has news of doesn't count, or a lost end would keep
    // the box yellow for ever.
    func escalatesFrom(_ rowId: String) -> Int? {
        let doing = doingLine(rowId)?.doing
        guard !Self.hasAgents(doing) else { return nil }
        return doing?.agents.compactMap(\.endedAt).max() ?? .min
    }

    // True when the turn of a background session ended on a question in ordinary words, as only
    // Claude Code can tell. A turn that the user stopped asks nothing.
    func asks(_ rowId: String, _ entry: AgentEntry) -> Bool {
        guard entry.isBackground, entry.jobState == .blocked, entry.waitingFor?.isEmpty ?? true,
            entry.status == .idle || entry.status == .busy
        else { return false }
        let doing = doingLine(rowId)?.doing
        let end = doing?.end ?? (liveOf(rowId) ? sessions[rowId]?.end : nil)
        return !Self.hasAgents(doing) && end?.isInterrupted != true
    }

    // True when the list says busy and the mod knows that neither a turn nor an agent runs, so it's
    // about a command in the background. The state of a job says so by itself, but a session in a
    // terminal has none. A state event that came later than the mod's line has the last word.
    func isAtRest(_ s: Session, _ entry: AgentEntry) -> Bool {
        guard entry.status == .busy, entry.jobState == nil, let line = doingLine(s.sessionId),
            line.at >= s.lastEventAt ?? .min
        else { return false }
        return line.doing.status == .idle && line.doing.turn == nil && !line.doing.hasWorkingAgents
    }

    // A question or an approval, or nil for a wait that nobody can name.
    private func waiting(_ s: Session, _ doing: LiveDoing?) -> SessionActivity.State? {
        switch doing?.request {
        case .questions: return .question
        case .approval: return .approval
        case .several, nil: break
        }
        switch doing?.waitingFor ?? s.waitingFor {
        case "input needed": return .question
        case "permission prompt", "sandbox request", "worker request": return .approval
        case nil: return s.promptIsQuestion.map { $0 ? .question : .approval }
        default: return nil
        }
    }

    // The agents with the branches of those in a worktree of their own.
    private func agents(_ doing: LiveDoing) -> [SessionAgent] {
        guard !doing.folders.isEmpty else { return doing.agents }
        return doing.agents.map { agent in
            var agent = agent
            agent.branch = doing.folders[agent.id].flatMap { branches[$0] }
            return agent
        }
    }

    // The worktrees that agents work in now, for the read of the branches.
    func agentFolders() -> [String] {
        sessions.keys.sorted().flatMap { rowId -> [String] in
            guard let doing = doingLine(rowId)?.doing else { return [] }
            return doing.agents.filter { !$0.state.ended }.compactMap { doing.folders[$0.id] }
        }
    }

    // MARK: - The recent activity

    // Note a box that's new. A turn that ends while its agents work on isn't the end of the work.
    mutating func noteBox(_ rowId: String, from old: MachineState.Box) {
        guard let s = sessions[rowId], let since = s.machine.box.since else { return }
        let name = shownName(s)
        switch (old, s.machine.box) {
        case (.yellow, .yellow), (.red(.prompt, _, _), .red(.prompt, _, _)),
            (.red(.error, _, _), .red(.error, _, _)), (_, .red(.escalated, _, _)), (_, .none),
            (.red(.question, _, _), .red(.question, _, _)):
            return
        case (_, .red(.question, _, _)):
            // The last line, as that's the one that asks.
            let lines = activityOf(s).lastResponse?.split(whereSeparator: \.isNewline)
            history.addQuestion(
                rowId, name: name, at: since, text: lines?.last.map(String.init))
        case (_, .yellow):
            let activity = activityOf(s)
            guard activity.state == .finished else { return }
            history.add(rowId, name: name, at: since, .finished, text: activity.lastResponse)
        case (_, .red(.error, _, _)):
            history.add(rowId, name: name, at: since, .error, text: s.problem)
        case (_, .red(.prompt, _, _)):
            let activity = activityOf(s)
            var text: String?
            var agent: String?
            switch activity.request {
            case .questions(let questions): text = questions.first?.text
            case .approval(_, let asking): agent = asking
            case .several, nil: break
            }
            if activity.state == .question {
                history.add(rowId, name: name, at: since, .question, text: text)
            } else if activity.state == .approval {
                history.add(rowId, name: name, at: since, .approval, agent: agent)
            }
        }
    }

    // Note the agents that ended since the last line. With no last line, as after a start of
    // Bifrost, the ends still have their own times.
    private mutating func noteAgents(_ rowId: String, from old: LiveDoing?, to new: LiveDoing) {
        guard let s = sessions[rowId] else { return }
        let before = Dictionary(
            (old?.agents ?? []).map { ($0.id, $0.endedAt) }, uniquingKeysWith: { $1 })
        for agent in new.agents {
            guard let end = agent.endedAt, before[agent.id] != .some(end) else { continue }
            guard agent.state == .finished || agent.state == .failed else { continue }
            history.add(
                rowId, name: shownName(s), at: end,
                agent.state == .failed ? .failed : .finished, agent: agent.task ?? "Agent")
        }
    }

    // What happened in a time away, or nil for nothing.
    package func recent(
        _ away: RecentActivity.Span, asleep: [RecentActivity.Span]
    ) -> RecentActivity? {
        history.recent(away, asleep: asleep, names: sessions.mapValues(shownName))
    }

    // MARK: - A session that ended by itself

    // Call it before the row parks. Only a background session whose turn ran until then, with no
    // goodbye from it, can have ended unexpectedly. One in a terminal ends when the user closes
    // the window.
    mutating func noteLost(_ rowId: String, at: Int) {
        guard let s = sessions[rowId], s.kind == .owned, s.machine.state != .parked,
            doingLine(rowId)?.doing.turn != nil
        else { return }
        sessions[rowId]?.lost = Session.Lost(at: at)
    }

    // The full list says how the job of a session that went ended. It's the only one that knows of
    // a claude stop in a terminal, so nothing is said until then, or when it doesn't know.
    mutating func confirmLost(_ rowId: String, _ job: AgentJobState?) {
        guard let s = sessions[rowId], let lost = s.lost, !lost.isConfirmed else { return }
        switch job {
        case .working, .blocked, .failed:
            sessions[rowId]?.lost?.isConfirmed = true
            history.add(
                rowId, name: shownName(s), at: lost.at, .error, text: Self.endedUnexpectedly)
        case .stopped, .done: sessions[rowId]?.lost = nil
        case nil: break
        }
    }

    // Somebody looked at the session. False when that changed nothing.
    package mutating func markSeen(_ rowId: String, at: Int) -> Bool {
        guard let machine = sessions[rowId]?.machine else { return false }
        let next = machine.looked(at: at, hasAgents: Self.hasAgents(doingLine(rowId)?.doing))
        guard next != machine else { return false }
        setMachine(rowId, next)
        sessions[rowId]?.lookedAt = at
        return true
    }

    // The user has seen that the session ended. It's a parked one from now on.
    package mutating func dismissEnded(_ rowId: String) { sessions[rowId]?.lost = nil }
}
