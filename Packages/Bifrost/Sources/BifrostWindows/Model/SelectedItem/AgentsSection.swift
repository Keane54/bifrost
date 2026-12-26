// The agents of a session in Selected Item: the counts, and the list once it's open
// (docs/behaviour/actions.md, "The agents of a session").
import BifrostSessions

package struct AgentsSection: Equatable {
    package struct Count: Equatable, Identifiable {
        package var text: String
        package var isRed = false
        package var id: String { text }
    }

    // One agent, with the agents it started below it, one step in.
    package struct Agent: Equatable {
        package var task: String
        package var words: ActivityWords
        package var runTime: String
        package var depth: Int
        // The facts under the agent that's picked.
        package var result: String?
        package var facts: [FactRow]
    }

    package enum Line: Equatable, Identifiable {
        case agent(id: String, Agent)
        // The ones that have ended fold into this line.
        case ended([Count], isOpen: Bool)

        package static let endedID = "ended"

        package var id: String {
            switch self {
            // Agents get a prefix, so none of them can have the ID of the fold.
            case .agent(let id, _): "agent:" + id
            case .ended: Self.endedID
            }
        }
    }

    package var counts: [Count]
    package var isOpen: Bool
    // Empty while the list is closed, as nobody sees it.
    package var lines: [Line]
    // The line with the stripe. It's always one of the lines.
    package var picked: String?

    // nil for a session with no agents, which then has no section at all.
    package static func of(
        _ activity: SessionActivity, isOpen: Bool, showsEnded: Bool, picked: String?, now: Int
    ) -> AgentsSection? {
        guard !activity.agents.isEmpty else { return nil }
        let lines = isOpen ? lines(activity, showsEnded: showsEnded, now: now) : []
        let stays = lines.contains { $0.id == picked }
        return AgentsSection(
            counts: running(activity, now: now) + ended(activity.endedAgents), isOpen: isOpen,
            lines: lines, picked: stays ? picked : lines.first?.id)
    }

    // The line that many steps from the picked one, or the nearest end.
    package func step(by step: Int) -> String? {
        guard !lines.isEmpty else { return nil }
        let index = lines.firstIndex { $0.id == picked } ?? 0
        return lines[min(max(index + step, 0), lines.count - 1)].id
    }

    // MARK: - The counts

    private static func running(_ activity: SessionActivity, now: Int) -> [Count] {
        // Each agent counts once, by what its line says.
        let all = activity.runningAgents
        let inactive = all.count { ActivityWords.isInactive($0, now: now) }
        return counts([
            (all.count - inactive, "running", false), (inactive, "inactive", false),
        ])
    }

    private static func ended(_ agents: [SessionAgent]) -> [Count] {
        func count(_ state: SessionAgent.State) -> Int { agents.count { $0.state == state } }
        return counts([
            (count(.finished), "finished", false), (count(.stopped), "interrupted", false),
            (count(.failed), "failed", true),
        ])
    }

    private static func counts(_ all: [(number: Int, word: String, isRed: Bool)]) -> [Count] {
        all.filter { $0.number > 0 }.map { Count(text: "\($0.number) \($0.word)", isRed: $0.isRed) }
    }

    // MARK: - The list

    private static func lines(_ activity: SessionActivity, showsEnded: Bool, now: Int) -> [Line] {
        let tasks = Dictionary(
            activity.agents.map { ($0.id, task($0)) }, uniquingKeysWith: { first, _ in first })
        func line(_ agent: SessionAgent, depth: Int) -> Line {
            .agent(id: agent.id, Self.agent(agent, depth: depth, tasks: tasks, now: now))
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
        var lines: [Line] = []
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

        let ended = activity.endedAgents
        guard !ended.isEmpty else { return lines }
        lines.append(.ended(Self.ended(ended), isOpen: showsEnded))
        guard showsEnded else { return lines }
        let latest = ended.sorted { one, two in
            if (one.state == .failed) != (two.state == .failed) { return one.state == .failed }
            return (one.endedAt ?? 0) > (two.endedAt ?? 0)
        }
        return lines + latest.map { line($0, depth: 0) }
    }

    // One that went quiet is inactive here as well, as its line and the count say.
    private static func rank(_ agent: SessionAgent, _ now: Int) -> Int {
        if agent.state == .approval { return 0 }
        return ActivityWords.isInactive(agent, now: now) ? 1 : 2
    }

    private static func task(_ agent: SessionAgent) -> String {
        [agent.task, agent.type].compactMap(\.self).first { !$0.isEmpty } ?? "Agent"
    }

    private static func agent(
        _ agent: SessionAgent, depth: Int, tasks: [String: String], now: Int
    ) -> Agent {
        let facts = [
            ("Started by", agent.parent.flatMap { tasks[$0] }), ("Type", agent.type),
            ("Branch", agent.branch),
        ]
        return Agent(
            task: task(agent), words: .of(agent, now: now),
            runTime: agent.runTime(now: now).map(ActivityWords.length) ?? "", depth: depth,
            result: agent.result,
            facts: facts.compactMap { label, value in
                value.map { FactRow(label: label, value: $0) }
            })
    }
}
