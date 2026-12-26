import BifrostFoundation
import BifrostSessions
import Foundation

// The field now of a line of the mod: what the session does at that moment, whole each time.
//
// | Field            | What it says                                                            |
// | ---------------- | ----------------------------------------------------------------------- |
// | status           | busy, waiting or idle, with waitingFor                                  |
// | turn, end, seen  | the start of the turn, { at, reason } of the last one, the last news    |
// | tool             | the main agent's running tool: { name, arg?, since }                    |
// | ask, asks        | { questions }, or one call { name, arg?, agent? }, or { several }, and  |
// |                  | how many calls and questions nobody has decided yet                     |
// | shells           | the commands in the background                                          |
// | agents           | { id, state, parent?, task?, type?, cwd?, start, end?, earlier?, seen,  |
// |                  | tool?, result? }                                                        |
//
// Every field can be missing, and a bad one goes without taking the rest along. The texts come from
// sessions and tools, so this is where they're masked and cut (ActivityText): nothing after this
// has the text as it came.
struct DoingFields: Decodable {
    private let status: String?
    private let waitingFor: String?
    private let turn: Double?
    private let end: EndFields?
    private let seen: Double?
    private let tool: ToolFields?
    private let ask: AskFields?
    private let asks: Int?
    private let shells: [String]
    private let agents: [AgentFields]

    private static let agentsMax = 200, shellsMax = 10

    private enum Key: String, CodingKey {
        case status, waitingFor, turn, end, seen, tool, ask, asks, shells, agents
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func value<T: Decodable>(_ key: Key) -> T? { try? c.decode(T.self, forKey: key) }
        func list<T: Decodable>(_ key: Key) -> [T] {
            (value(key) as [Lenient<T>]?)?.compactMap(\.decoded) ?? []
        }
        status = value(.status)
        waitingFor = value(.waitingFor)
        turn = value(.turn)
        end = value(.end)
        seen = value(.seen)
        tool = value(.tool)
        ask = value(.ask)
        asks = value(.asks)
        shells = list(.shells)
        agents = list(.agents)
    }

    // The values with no time after now, as a time in the future would count backwards.
    func value(now: Int) -> LiveDoing {
        var doing = LiveDoing(
            status: status.flatMap(AgentStatus.init(rawValue:)),
            waitingFor: waitingFor.map { String(cleanText($0).prefix(LiveLimits.textMax)) },
            turn: clamped(turn, now: now), seen: clamped(seen, now: now), tool: tool?.run(now: now),
            undecided: max(0, asks ?? 0),
            background: shells.prefix(Self.shellsMax).compactMap { ActivityText.command($0) })
        if let end, let at = clamped(end.at, now: now) {
            doing.end = LiveDoing.End(
                at: at, isInterrupted: end.reason == "aborted", isError: end.reason == "error")
        }
        for fields in agents.prefix(Self.agentsMax) {
            guard let agent = fields.agent(now: now) else { continue }
            doing.agents.append(agent)
            // Only a worktree says anything that the session's own branch doesn't.
            if let cwd = fields.cwd, !hasUnsafeCharacter(cwd), WorktreeRoot(cwd: cwd) != nil {
                doing.folders[agent.id] = cwd
            }
        }
        doing.agents.sort { ($0.startedAt ?? 0, $0.id) < ($1.startedAt ?? 0, $1.id) }
        doing.request = ask?.request(agents: doing.agents)
        if case .approval = doing.request, let id = ask?.agent,
            let index = doing.agents.firstIndex(where: { $0.id == id }),
            !doing.agents[index].state.ended
        {
            doing.agents[index].state = .approval
        }
        return doing
    }
}

// A time of the mod in milliseconds, or nil for none.
private func clamped(_ value: Double?, now: Int) -> Int? {
    guard let value, value > 0 else { return nil }
    return value >= Double(now) ? now : Int(value)
}

private struct EndFields: Decodable {
    let at: Double
    let reason: String?
}

private struct ToolFields: Decodable {
    let name: String
    let arg: String?
    let since: Double?

    func run(now: Int) -> ToolRun? {
        let (text, isCommand) = ActivityText.tool(name, arg)
        return ToolRun(text, since: clamped(since, now: now) ?? now, isCommand: isCommand)
    }
}

private struct AskFields: Decodable {
    struct Question: Decodable {
        let text: String
        let choices: [String]?
    }

    let several: Bool?
    let questions: [Question]?
    let name: String?
    let arg: String?
    let agent: String?

    func request(agents: [SessionAgent]) -> SessionRequest? {
        if several == true { return .several }
        if let questions {
            let shown = questions.prefix(4).compactMap(Self.shown)
            return shown.isEmpty ? nil : .questions(shown)
        }
        guard let name else { return nil }
        let task = agent.map { id in agents.first { $0.id == id }?.task ?? "an agent" }
        return .approval(ActivityText.subject(name, arg), agent: task)
    }

    private static func shown(_ question: Question) -> SessionQuestion? {
        guard let text = ActivityText.prose(question.text, max: ActivityText.questionMax) else {
            return nil
        }
        let choices = (question.choices ?? []).prefix(10)
            .compactMap { ActivityText.prose($0, max: ActivityText.choiceMax) }
        return SessionQuestion(text, choices: choices)
    }
}

private struct AgentFields: Decodable {
    enum State: String, Decodable {
        case running, lost, finished, failed, stopped

        var shown: SessionAgent.State {
            switch self {
            case .running: .working
            case .lost: .inactive
            case .finished: .finished
            case .failed: .failed
            case .stopped: .stopped
            }
        }
    }

    let id: String
    let state: State
    let parent: String?
    let task: String?
    let type: String?
    let cwd: String?
    let start: Double?
    let end: Double?
    let earlier: Double?
    let seen: Double?
    let tool: ToolFields?
    let result: String?

    func agent(now: Int) -> SessionAgent? {
        let id = cleanText(id)
        guard !id.isEmpty, id.count <= LiveLimits.textMax else { return nil }
        let start = clamped(start, now: now)
        var agent = SessionAgent(id: id, state: state.shown)
        agent.parent = parent.map { cleanText($0) }
        agent.task = ActivityText.prose(task, max: ActivityText.taskMax)
        agent.type = ActivityText.prose(type, max: ActivityText.taskMax)
        agent.tool = tool?.run(now: now)
        agent.lastActivityAt = clamped(seen, now: now)
        agent.startedAt = start
        if state.shown.ended { agent.endedAt = max(clamped(end, now: now) ?? now, start ?? 0) }
        agent.earlier = .milliseconds(clamped(earlier, now: now) ?? 0)
        agent.result = ActivityText.ending(result, max: ActivityText.resultMax)
        return agent
    }
}
