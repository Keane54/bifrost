// What the Activity tab of Selected Item shows (docs/behaviour/actions.md, "The Activity tab"): the
// agents of the session, what it runs in the background, and what happened while the user was away.
import BifrostSessions

package struct ActivityPart: Equatable {
    // One agent, with the agents it started below it, one step in.
    package struct Agent: Equatable, Identifiable {
        package var id: String
        package var task: String
        package var words: ActivityWords
        // What it's doing or how it ended, and since when or for how long.
        package var line: String
        package var depth: Int
        // What shows once the line is open.
        package var result: String?
        package var facts: [FactRow]
        package var isOpen: Bool
    }

    // One thing that happened while the user was away.
    package struct Event: Equatable, Identifiable {
        package var id: Int
        package var time: String
        package var text: String
        package var kind: String
        package var isRed: Bool
    }

    package var agents: [Agent] = []
    // The one with the stripe while the list has the keyboard.
    package var picked: String?
    package var background: [String] = []
    // How long the user was away: "4h".
    package var away = ""
    package var events: [Event] = []
    // What runs now, for the number on the tab.
    package var running = 0

    package init() {}

    package var isEmpty: Bool { agents.isEmpty && background.isEmpty && events.isEmpty }

    package init(
        _ activity: SessionActivity, recent: RecentActivity? = nil, session: String = "",
        open: Set<String> = [], picked: String? = nil, now: Int
    ) {
        agents = Self.agents(activity, open: open, now: now)
        self.picked = agents.contains { $0.id == picked } ? picked : agents.first?.id
        background = activity.background
        running = activity.runningAgents.count + activity.background.count
        guard let recent, let own = recent.sessions.first(where: { $0.id == session }) else {
            return
        }
        away = Self.length(recent.away)
        events = own.events.map { event in
            Event(
                id: event.id, time: TimeText.clockOrDay(event.at, now: now),
                text: event.agent ?? event.text ?? "", kind: Self.word(event),
                isRed: event.kind == .failed || event.kind == .error)
        }
    }

    // The agent that many steps from the picked one, or the nearest end.
    package func step(by step: Int) -> String? {
        guard !agents.isEmpty else { return nil }
        let index = agents.firstIndex { $0.id == picked } ?? 0
        return agents[min(max(index + step, 0), agents.count - 1)].id
    }

    // MARK: - The agents

    private static func agents(
        _ activity: SessionActivity, open: Set<String>, now: Int
    ) -> [Agent] {
        let tasks = Dictionary(
            activity.agents.map { ($0.id, task($0)) }, uniquingKeysWith: { first, _ in first })
        func line(_ agent: SessionAgent, depth: Int) -> Agent {
            Self.agent(agent, depth: depth, tasks: tasks, isOpen: open.contains(agent.id), now: now)
        }
        // What needs somebody first, then the longest run. All of them grow at the same pace, so
        // the lines stay where they are.
        let running = activity.runningAgents.sorted { one, two in
            let (first, second) = (rank(one, now), rank(two, now))
            if first != second { return first < second }
            return (one.runTime(now: now) ?? .zero) > (two.runTime(now: now) ?? .zero)
        }
        let ids = Set(running.map(\.id))
        let children = Dictionary(grouping: running) { agent in
            agent.parent.flatMap { ids.contains($0) ? $0 : nil }
        }
        var lines: [Agent] = []
        var seen: Set<String> = []
        func add(_ agents: [SessionAgent], depth: Int) {
            for agent in agents where seen.insert(agent.id).inserted {
                lines.append(line(agent, depth: depth))
                add(children[agent.id] ?? [], depth: depth + 1)
            }
        }
        add(children[nil] ?? [], depth: 0)
        // Two that name each other as the parent have nobody above them, and still show.
        add(running, depth: 0)
        let ended = activity.endedAgents.sorted { one, two in
            if (one.state == .failed) != (two.state == .failed) { return one.state == .failed }
            return (one.endedAt ?? 0) > (two.endedAt ?? 0)
        }
        return lines + ended.map { line($0, depth: 0) }
    }

    // One that went quiet is inactive here as well, as its line says.
    private static func rank(_ agent: SessionAgent, _ now: Int) -> Int {
        if agent.state == .approval { return 0 }
        return ActivityWords.isInactive(agent, now: now) ? 1 : 2
    }

    private static func task(_ agent: SessionAgent) -> String {
        [agent.task, agent.type].compactMap(\.self).first { !$0.isEmpty } ?? "Agent"
    }

    private static func agent(
        _ agent: SessionAgent, depth: Int, tasks: [String: String], isOpen: Bool, now: Int
    ) -> Agent {
        let facts = [
            ("Started by", agent.parent.flatMap { tasks[$0] }), ("Type", agent.type),
            ("Branch", agent.branch),
        ]
        let words = ActivityWords.of(agent, now: now)
        let isRunning = agent.state == .working || agent.state == .approval
        let time = agent.runTime(now: now).map { ", " + ActivityWords.length($0) } ?? ""
        return Agent(
            id: agent.id, task: task(agent), words: words,
            line: isRunning && !ActivityWords.isInactive(agent, now: now)
                ? (agent.tool?.text ?? words.state) + time : words.text,
            depth: depth, result: agent.result,
            facts: facts.compactMap { label, value in
                value.map { FactRow(label: label, value: $0) }
            }, isOpen: isOpen)
    }

    // MARK: - While the user was away

    private static func word(_ event: RecentActivity.Event) -> String {
        switch event.kind {
        case .finished: event.agent == nil ? "New response" : "Finished"
        case .failed: "Failed"
        case .error: "Error"
        case .interrupted: "Interrupted"
        case .question: "Question"
        case .approval: "Requires approval"
        }
    }

    // "4h", or "45m" for less than an hour.
    private static func length(_ span: RecentActivity.Span) -> String {
        let minutes = Int(span.length.components.seconds / 60)
        return minutes < 60 ? "\(minutes)m" : "\((minutes + 30) / 60)h"
    }
}
