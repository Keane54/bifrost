// The list of Selected Item (docs/behaviour/actions.md, "What runs and what happened"): what the
// session runs now, and under it what happened in it since Bifrost started, newest first.
import BifrostSessions
import Foundation

package struct ActivityPart: Equatable {
    package struct Line: Equatable, Identifiable {
        package enum ID: Hashable, Sendable {
            // The same one while the agent runs and once it has ended.
            case agent(String)
            // Two of the same command can run at once.
            case command(String, copy: Int)
            case event(Int)
        }

        package enum Sign: Equatable, Sendable {
            case state(ActivityWords.Sign)
            case newResponse
            // An agent that did what it was asked.
            case done
            case command
        }

        // What shows once the line of an agent is open.
        package struct More: Equatable, Sendable {
            package var result: String?
            package var facts: [FactRow]
        }

        package var id: ID
        // How long it has run, or when it happened. The time of a command isn't known.
        package var time = ""
        // The whole time of something that wasn't today.
        package var timeTip = ""
        package var sign: Sign
        // The task or the command, or the state of what happened.
        package var title: String
        package var isRed = false
        // What the agent's doing, or what was said or asked.
        package var text: String?
        // True for something that happened, which is in words and not in code.
        package var isEvent = false
        // How many agents are above this one.
        package var depth = 0
        // Only the line of an agent opens.
        package var more: More?
        package var isOpen = false
    }

    package var running: [Line] = []
    package var happened: [Line] = []

    package init() {}

    package var isEmpty: Bool { running.isEmpty && happened.isEmpty }
    package var lines: [Line] { running + happened }

    // history has the newest first. While the card of the session shows, hasCard is true, and what
    // it has in full isn't here as well.
    package init(
        _ activity: SessionActivity, history: [SessionEvent] = [], hasCard: Bool = false,
        open: Set<Line.ID> = [], now: Int
    ) {
        let past = Past(activity, history: history, hasCard: hasCard, now: now)
        self.init(activity, happened: past.lines, open: open, now: now)
    }

    // happened has the lines of Past, which there can be a thousand of.
    package init(
        _ activity: SessionActivity, happened: [Line], open: Set<Line.ID> = [], now: Int
    ) {
        let tasks = Self.tasks(activity.agents)
        running = Self.agents(activity, now: now).map { agent, depth in
            Self.line(agent, depth: depth, tasks: tasks, now: now)
        }
        var copies: [String: Int] = [:]
        running += activity.background.map { command in
            copies[command, default: 0] += 1
            return Line(
                id: .command(command, copy: copies[command] ?? 1), sign: .command, title: command)
        }
        self.happened = happened
        guard !open.isEmpty else { return }
        for index in running.indices { running[index].isOpen = open.contains(running[index].id) }
        for index in happened.indices where happened[index].more != nil {
            self.happened[index].isOpen = open.contains(happened[index].id)
        }
    }

    // Everything that the lines of what happened come from. They're only other ones when this is.
    package struct Past: Equatable {
        private let events: [SessionEvent]
        private let agents: [SessionAgent]
        private let inCard: SessionEvent.ID?
        // The times only depend on the day.
        private let today: Int

        package init(
            _ activity: SessionActivity, history: [SessionEvent], hasCard: Bool, now: Int
        ) {
            events = history
            agents = activity.agents
            inCard = hasCard ? ActivityPart.inTheCard(activity, history) : nil
            let time = Date(timeIntervalSince1970: Double(now) / 1000)
            today = Calendar.current.startOfDay(for: time).millisecondsSince1970
        }

        package var lines: [Line] {
            let tasks = ActivityPart.tasks(agents)
            // An agent that was woken again has more than one end, and only its last one is the
            // agent.
            var known = Set(agents.filter { !$0.state.ended }.map(\.id))
            return events.filter { $0.id != inCard }.map { event in
                let isLast = event.agent.map { known.insert($0.id).inserted } ?? false
                return ActivityPart.line(event, isLast: isLast, agents, tasks: tasks, now: today)
            }
        }
    }

    // These lines for as long as somebody's at the ones in old: those stay in their order with
    // what they say now, also the ones that have ended, and only new ones come in above them.
    package func holding(_ old: ActivityPart) -> ActivityPart {
        let new = Dictionary(lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let known = Set(old.lines.map(\.id))
        var held = self
        held.running =
            running.filter { !known.contains($0.id) } + old.running.map { new[$0.id] ?? $0 }
        held.happened =
            happened.filter { !known.contains($0.id) } + old.happened.map { new[$0.id] ?? $0 }
        return held
    }

    // The one that the keyboard is on: the picked one, or the first. When the picked one has gone
    // it's the next that was under it in old, or else over it.
    package func picked(_ id: Line.ID?, after old: ActivityPart = ActivityPart()) -> Line.ID? {
        let there = Set(lines.map(\.id))
        if let id, there.contains(id) { return id }
        let before = old.lines.map(\.id)
        let place = before.firstIndex { $0 == id } ?? before.endIndex
        let near = place == before.endIndex ? [] : before[place...] + before[..<place].reversed()
        return near.first(where: there.contains) ?? lines.first?.id
    }

    // The line that many steps from there, or the nearest end.
    package func step(from id: Line.ID?, by step: Int) -> Line.ID? {
        guard !isEmpty else { return nil }
        let index = lines.firstIndex { $0.id == picked(id) } ?? 0
        return lines[min(max(index + step, 0), lines.count - 1)].id
    }

    // MARK: - What runs

    // An agent is under the one that started it, one step in.
    private static func agents(
        _ activity: SessionActivity, now: Int
    ) -> [(agent: SessionAgent, depth: Int)] {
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
        var lines: [(SessionAgent, Int)] = []
        var seen: Set<String> = []
        func add(_ agents: [SessionAgent], depth: Int) {
            for agent in agents where seen.insert(agent.id).inserted {
                lines.append((agent, depth))
                add(children[agent.id] ?? [], depth: depth + 1)
            }
        }
        add(children[nil] ?? [], depth: 0)
        // Two that name each other as the parent have nobody above them, and still show.
        add(running, depth: 0)
        return lines
    }

    // One that went quiet is inactive here as well, as its line says.
    private static func rank(_ agent: SessionAgent, _ now: Int) -> Int {
        if agent.state == .approval { return 0 }
        return ActivityWords.isInactive(agent, now: now) ? 1 : 2
    }

    private static func tasks(_ agents: [SessionAgent]) -> [String: String] {
        Dictionary(agents.map { ($0.id, task($0)) }, uniquingKeysWith: { first, _ in first })
    }

    private static func task(_ agent: SessionAgent) -> String {
        [agent.task, agent.type].compactMap(\.self).first { !$0.isEmpty } ?? "Agent"
    }

    private static func line(
        _ agent: SessionAgent, depth: Int, tasks: [String: String], now: Int
    ) -> Line {
        let words = ActivityWords.of(agent, now: now)
        let ran = agent.runTime(now: now).map { Int($0.components.seconds) * 1000 }
        let isQuiet = agent.state == .approval || ActivityWords.isInactive(agent, now: now)
        return Line(
            id: .agent(agent.id), time: ran.map { OverviewFormat.age(now - $0, now: now) } ?? "",
            sign: .state(words.sign), title: task(agent),
            text: isQuiet ? words.text : agent.tool?.text ?? words.state, depth: depth,
            more: more(agent, tasks: tasks))
    }

    private static func more(_ agent: SessionAgent, tasks: [String: String]) -> Line.More {
        let facts = [
            ("Started by", agent.parent.flatMap { tasks[$0] }), ("Type", agent.type),
            ("Branch", agent.branch),
        ]
        return Line.More(
            result: agent.result,
            facts: facts.compactMap { label, value in value.map { FactRow(label, $0) } })
    }

    // MARK: - What happened

    // The newest of the session itself, when that's what its card is about. A session that works
    // has gone on since.
    private static func inTheCard(
        _ activity: SessionActivity, _ history: [SessionEvent]
    ) -> SessionEvent.ID? {
        let kind: SessionEvent.Kind? =
            switch activity.state {
            case .question: .question
            case .approval: .approval
            case .error: .error
            case .finished: .finished
            case .interrupted: .interrupted
            case .working, .waitingForAgents, .parked, nil: nil
            }
        let newest = history.first { $0.agent == nil }
        return newest?.kind == kind ? newest?.id : nil
    }

    private static func line(
        _ event: SessionEvent, isLast: Bool, _ agents: [SessionAgent], tasks: [String: String],
        now: Int
    ) -> Line {
        // Its branch is only known in the session itself.
        let agent = event.agent.map { ended in
            agents.first { $0.id == ended.id && $0.endedAt == ended.endedAt } ?? ended
        }
        let when = TimeText.when(event.at, now: now)
        let time = TimeText.clockOrDate(event.at, now: now)
        return Line(
            id: agent.flatMap { isLast ? .agent($0.id) : nil } ?? .event(event.id), time: time,
            timeTip: when == time ? "" : when, sign: sign(event), title: state(event),
            isRed: event.kind == .failed || event.kind == .error,
            text: agent.map(task) ?? text(event), isEvent: true,
            more: agent.map { more($0, tasks: tasks) })
    }

    private static func sign(_ event: SessionEvent) -> Line.Sign {
        switch event.kind {
        case .finished: event.agent == nil ? .newResponse : .done
        case .failed, .error: .state(.error)
        case .interrupted: .state(.interrupted)
        case .question, .approval: .state(.asks)
        }
    }

    private static func state(_ event: SessionEvent) -> String {
        let isAgent = event.agent != nil
        return switch event.kind {
        case .finished: isAgent ? "Agent finished" : SessionGroup.newResponseState
        case .failed: "Agent failed"
        case .error: "Error"
        case .interrupted: isAgent ? "Agent interrupted" : "Interrupted"
        case .question: "Question"
        case .approval: "Requires approval"
        }
    }

    // On one line, without the marks of its Markdown.
    private static func text(_ event: SessionEvent) -> String? {
        let text = event.text.map {
            event.kind == .finished || event.kind == .interrupted
                ? OverviewLine.start(of: $0) : OverviewLine.oneLine($0)
        }
        return text?.isEmpty == true ? nil : text
    }
}
