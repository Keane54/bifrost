// What a session does at one moment, as the Live details mod tells it: whole each time, so a line
// that's lost is put right by the next one. The texts are masked and cut already (ActivityText).
package struct LiveDoing: Sendable, Equatable {
    package struct End: Sendable, Equatable {
        package var at: Int
        package var isInterrupted: Bool
        package var isError: Bool

        package init(at: Int, isInterrupted: Bool = false, isError: Bool = false) {
            self.at = at
            self.isInterrupted = isInterrupted
            self.isError = isError
        }
    }

    // nil when this Claude Code doesn't say.
    package var status: AgentStatus?
    package var waitingFor: String?
    // The start of the main agent's turn while one runs, and how the last one ended.
    package var turn: Int?
    package var end: End?
    package var seen: Int?
    package var tool: ToolRun?
    package var request: SessionRequest?
    // The calls and questions that nobody has decided yet, whatever the status says.
    package var undecided: Int
    package var background: [String]
    package var agents: [SessionAgent]
    // The folder of each agent that has one of its own, by the agent's ID.
    package var folders: [String: String]

    package init(
        status: AgentStatus? = nil, waitingFor: String? = nil, turn: Int? = nil, end: End? = nil,
        seen: Int? = nil, tool: ToolRun? = nil, request: SessionRequest? = nil, undecided: Int = 0,
        background: [String] = [], agents: [SessionAgent] = [], folders: [String: String] = [:]
    ) {
        self.status = status
        self.waitingFor = waitingFor
        self.turn = turn
        self.end = end
        self.seen = seen
        self.tool = tool
        self.request = request
        self.undecided = undecided
        self.background = background
        self.agents = agents
        self.folders = folders
    }

    // True while an agent works. One that nobody has news of doesn't count, or a missed end would
    // leave its session waiting for ever.
    package var hasWorkingAgents: Bool {
        agents.contains { $0.state == .working || $0.state == .approval }
    }
}
