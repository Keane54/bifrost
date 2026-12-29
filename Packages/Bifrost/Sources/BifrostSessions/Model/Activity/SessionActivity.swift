// What a session and its agents are doing, as plain values for the views. Every fact can be
// missing, and a view leaves out what's missing: it never says why. All times are milliseconds
// since 1970, as everywhere in the registry. The texts come from sessions and tools, so they're
// masked and cut before they get here. They live in memory only and never go in a log.

package struct SessionActivity: Sendable, Equatable {
    package enum State: Sendable, CaseIterable {
        case working
        // Its own turn has ended and agents are still running (runningAgents).
        case waitingForAgents
        case question
        case approval
        // The turn has ended. Nothing says that the work is right.
        case finished
        case interrupted
        case error
        case parked
    }

    // nil when nothing better is known than SessionRow.state, which then keeps its own word.
    package var state: State?
    // When the state began. For a working session that's the start of the turn.
    package var since: Int?
    // The last sign of life of a session that's heard as it works. nil means that only the session
    // list is known, so a working session is "Working..." with nothing after it.
    package var lastActivityAt: Int?
    // The tool that runs now.
    package var tool: ToolRun?
    // What the session waits for. nil with the state question or approval means that only the wait
    // is known, and not what it's about.
    package var request: SessionRequest?
    // The commands that still run in the background after the turn, oldest first.
    package var background: [String]
    // The reason of the state error.
    package var problem: String?
    // The last response as Markdown, or the start of a long one, also of a turn that was
    // interrupted. The question in ordinary words at its end is in request while it's open.
    package var lastResponse: String?
    // When it came, which also tells it from the next one.
    package var respondedAt: Int?
    // There's more of it in the session.
    package var isResponseCut: Bool
    // Every agent of the session that's known, in the order they started.
    package var agents: [SessionAgent]

    package init(
        state: State? = nil, since: Int? = nil, lastActivityAt: Int? = nil, tool: ToolRun? = nil,
        request: SessionRequest? = nil, background: [String] = [], problem: String? = nil,
        lastResponse: String? = nil, respondedAt: Int? = nil, isResponseCut: Bool = false,
        agents: [SessionAgent] = []
    ) {
        self.state = state
        self.since = since
        self.lastActivityAt = lastActivityAt
        self.tool = tool
        self.request = request
        self.background = background
        self.problem = problem
        self.lastResponse = lastResponse
        self.respondedAt = respondedAt
        self.isResponseCut = isResponseCut
        self.agents = agents
    }

    // The agents that haven't ended, as far as anybody knows.
    package var runningAgents: [SessionAgent] { agents.filter { !$0.state.ended } }
    package var endedAgents: [SessionAgent] { agents.filter(\.state.ended) }
}

// A tool that runs, in the words of the State column: "npm test", "editing totals.ts".
package struct ToolRun: Sendable, Equatable {
    package var text: String
    package var since: Int
    // True for a command, which a view shows in the code font.
    package var isCommand: Bool

    package init(_ text: String, since: Int, isCommand: Bool = false) {
        self.text = text
        self.since = since
        self.isCommand = isCommand
    }
}

// What a session asks for.
package enum SessionRequest: Sendable, Equatable {
    // One or more questions, each with its choices.
    case questions([SessionQuestion])
    // The one call that waits for a yes. agent is the task of the agent that made it, or nil for
    // the session itself.
    case approval(ApprovalSubject, agent: String?)
    // More than one call is undecided, and nothing says which one the prompt is about.
    case several
}

package struct SessionQuestion: Sendable, Equatable {
    package var text: String
    package var choices: [String]

    package init(_ text: String, choices: [String] = []) {
        self.text = text
        self.choices = choices
    }
}

package enum ApprovalSubject: Sendable, Equatable {
    case command(String)
    // The path of a file that a tool wants to change or read.
    case file(String)
    // Any other tool, by its name.
    case tool(String)

    package var text: String {
        switch self {
        case .command(let text), .file(let text), .tool(let text): text
        }
    }
}

// An agent of a session.
package struct SessionAgent: Sendable, Equatable, Identifiable {
    package enum State: Sendable, CaseIterable {
        case working
        // The one undecided call of the session is this agent's.
        case approval
        // Nobody has heard its end, and the session's own list doesn't have it any more.
        case inactive
        case finished
        case failed
        // Somebody stopped it.
        case stopped

        package var ended: Bool {
            switch self {
            case .working, .approval, .inactive: false
            case .finished, .failed, .stopped: true
            }
        }
    }

    package var id: String
    // The agent that started this one, when it's in the same list. nil for one the session
    // started, and for one whose parent isn't known.
    package var parent: String?
    package var state: State
    package var task: String?
    package var type: String?
    package var tool: ToolRun?
    package var lastActivityAt: Int?
    // The start and the end of its latest run. An agent can be woken again.
    package var startedAt: Int?
    package var endedAt: Int?
    // The time of its earlier runs.
    package var earlier: Duration
    // The end of its answer, or the reason why it failed.
    package var result: String?
    // The branch it works on, when it has a worktree of its own.
    package var branch: String?

    package init(
        id: String, parent: String? = nil, state: State = .working, task: String? = nil,
        type: String? = nil, tool: ToolRun? = nil, lastActivityAt: Int? = nil,
        startedAt: Int? = nil, endedAt: Int? = nil, earlier: Duration = .zero,
        result: String? = nil, branch: String? = nil
    ) {
        self.id = id
        self.parent = parent
        self.state = state
        self.task = task
        self.type = type
        self.tool = tool
        self.lastActivityAt = lastActivityAt
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.earlier = earlier
        self.result = result
        self.branch = branch
    }

    // How long it has run, without the time between two runs. An inactive agent counts up to its
    // last sign of life, as nobody knows about the time after it.
    package func runTime(now: Int) -> Duration? {
        guard let startedAt else { return nil }
        let end = endedAt ?? (state == .inactive ? lastActivityAt ?? startedAt : now)
        return earlier + .milliseconds(max(0, end - startedAt))
    }
}
