import type {
  AgentInfo,
  EngineInterface,
  PromptSubmitInput,
  Register,
  SessionUsage,
} from 'claude-code'

// The Live details mod of Bifrost.
// The mod sends one line for each event to the Bifrost socket on this Mac.
// It never waits for a send before the engine continues.
// A missing socket fails in about 1 ms and shows nothing.
// It answers one thing, and only for its own tool: how full the plan's limits are (limitsLeft).
//
// Each line is one JSON object in one HTTP POST over the socket. Each line has v, kind, sid,
// at and seq, and the fields of its kind. The Bifrost parser
// (Packages/Bifrost/Sources/BifrostLive/Model/LiveLine.swift) has the table of the kinds. This
// file keeps its own copy and imports nothing from Bifrost.

const URL = 'http://bifrost/v1/event'
const SOCKET = '/.bifrost/live.sock'
const VERSION = 1
const ANSWER_MAX = 4000
const TEXT_MAX = 200
const TRANSCRIPT_PATH_MAX = 1024
const USAGE_DELAY_MS = 2500
const HEARTBEAT_MS = 30_000
const END_WAIT_MS = 200
// The longest wait for the Claude Code version. Then the usage line goes out without it.
const VERSION_WAIT_MS = 500
// The time from /clear to the usage line of the new session ID. The row of the new ID then gets
// its model and cost before its first prompt.
const CLEAR_USAGE_DELAY_MS = 1000
// The limit of sends that have not settled. A Bifrost that hangs never answers a send. The mod
// then drops new lines and does not open more connections. Bifrost gets the state again at the
// next line or the next heartbeat.
const MAX_IN_FLIGHT = 32
// The least time between two lines that only say which tool runs now. Fifteen agents can start
// dozens of tools in a second, and nobody reads that fast. A question, a prompt, or an agent that
// starts or ends doesn't wait for it.
const DOING_GAP_MS = 2000
// How long after an agent starts or ends the mod asks for the session's own list of agents.
const CORRECT_DELAY_MS = 1500
// An agent this young can be missing from that list without having ended.
const YOUNG_AGENT_MS = 5000
const LIST_WAIT_MS = 5000
// The most agents of a line, and how many of the ended ones bring their answer. Bifrost refuses a
// body over 65,536 bytes, so a line that comes near loses the answers first, then ended agents.
const RUNNING_MAX = 100
const ENDED_MAX = 60
const AGENTS_MAX = 500
const RESULTS_MAX = 20
const DOING_BYTES_MAX = 40_000
// Bifrost hides tokens and shows much less than these, so a cut never leaves half a token in view.
const COMMAND_MAX = 1000
const QUESTION_MAX = 1000
const RESULT_MAX = 600
const ERROR_MAX = 400
const ID_MAX = 100

type Kind =
  | 'session.start'
  | 'session.end'
  | 'turn.start'
  | 'prompt'
  | 'ask'
  | 'tool.done'
  | 'permission'
  | 'turn.complete'
  | 'stop.failure'
  | 'usage'
  | 'doing'

type Data = Record<string, unknown>

// The prompt origins that a person starts: Enter at the prompt (composer, also through claude
// attach), a Remote Control client (bridge), the host of an SDK or -p session (sdk) and a ping from
// Slack (slack-ping). It's the same list Claude Code's own sec-default mod uses to decide that a
// person prompted. human is the engine's name for typed input before the hook layer turns it into
// composer or bridge, so it's only here in case a build ever hands it through as it is.
const PERSON_ORIGINS: ReadonlySet<string> = new Set([
  'bridge',
  'composer',
  'human',
  'sdk',
  'slack-ping',
])
type Figures = Pick<SessionUsage, 'context' | 'cost' | 'rateLimits'>

// The values of the newest classic.Stop input of one session.
interface Details {
  effort?: string
  permissionMode?: string
  transcriptPath?: string
}

// A tool that runs, or that wants to. arg is the command or the path, and only for the tools whose
// input is one, as anything else could hold what nobody expects to see.
interface Tool {
  name: string
  arg?: string
  since: number
  agent?: string
}

interface Agent {
  id: string
  parent?: string
  task?: string
  type?: string
  cwd?: string
  // A workflow's agent or a teammate. Claude Code sends no report for those, and the list doesn't
  // have a workflow's, so the end of the turn is the end of the run.
  isEndOfTurnTheEnd?: boolean
  state: 'running' | 'lost' | 'finished' | 'failed' | 'stopped'
  // The start and the end of the latest run, and the time of the runs before it.
  start: number
  end?: number
  earlier: number
  // Its last sign of life.
  seen: number
  // The turn has ended, and the report hasn't come yet.
  turnEnd?: { at: number; state: 'finished' | 'failed' | 'stopped'; text?: string }
  result?: string
}

// What the session does now. The mod keeps it whole and sends it whole, so a line that gets lost,
// or a Bifrost that starts late, is put right by the next one.
interface Doing {
  status?: string
  waitingFor?: string
  // The start of the main agent's turn while one runs.
  turn?: number
  end?: { at: number; reason: string }
  seen: number
  // The calls that haven't answered, of every agent, by call ID.
  tools: Map<string, Tool>
  // Those that Claude Code said to ask about and that nobody has decided yet.
  undecided: Map<string, Tool>
  questions: Map<string, { text: string; choices: string[] }[]>
  agents: Map<string, Agent>
  // The commands in the background, by task ID.
  shells: Map<string, { command: string; since: number }>
  // classic.Stop gave the list of background commands in this turn.
  isShellListKnown: boolean
}

function nothing(): Doing {
  return {
    agents: new Map(),
    isShellListKnown: false,
    questions: new Map(),
    seen: Date.now(),
    shells: new Map(),
    tools: new Map(),
    undecided: new Map(),
  }
}

// The order number of each line. It increases for each send of this module load.
let seq = 0
// HOME, read one time for each module load.
let home: Promise<string | undefined> | undefined
// The number of sends that have not settled.
let inFlight = 0
// The Claude Code version, after the first answer of $.session.version().
let claudeVersion: string | undefined
// The version read that did not settle yet. The next usage line waits for it again.
let versionRead: Promise<void> | undefined
// The values of each session, by session ID. A session has no entry until its first
// classic.Stop. session.end removes the entry of its session. So after /clear, a line of the
// new session ID never has the values of the old session.
const details = new Map<string, Details>()
let doing = nothing()
// The time of the last doing line, and true while one is on its way.
let doingSentAt = 0
let isDoingInFlight = false
// A change that goes with the next line: soon after DOING_GAP_MS, or now as soon as the line on its
// way has gone.
let nextDoing: 'now' | 'soon' | undefined
// True while a read of the session's own list of agents is planned or runs.
let isCorrecting = false
// Names a call that has no ID of its own.
let unnamed = 0

function cut(value: unknown, max = TEXT_MAX): string {
  return String(value).slice(0, max)
}

// Cut a value that is known. An unknown value stays undefined, so the line does not have it.
function cutKnown(value: string | undefined, max = TEXT_MAX): string | undefined {
  return value === undefined ? undefined : cut(value, max)
}

// Return the path when it has at most TRANSCRIPT_PATH_MAX characters, else undefined. The mod
// does not cut a path, because a cut path names another file.
function wholePath(path: string | undefined): string | undefined {
  return path !== undefined && path.length <= TRANSCRIPT_PATH_MAX ? path : undefined
}

// Note something for Bifrost. Whatever goes wrong in here, the session never hears of it, so every
// hook below does its own work in a quietly() and hands the event on in any case.
function quietly<T>(work: () => T): T | undefined {
  try {
    return work()
  } catch {
    return undefined
  }
}

// The start or the end of a text, cut between two words, so that no half of a token is left.
function cutWords(value: unknown, max: number, from: 'start' | 'end' = 'start') {
  if (typeof value !== 'string' || value === '') return undefined
  if (value.length <= max) return value
  const part = from === 'start' ? value.slice(0, max) : value.slice(-max)
  return part.replace(from === 'start' ? /\S+$/ : /^\S+/, '').trim() || undefined
}

function readHome($: EngineInterface): Promise<string | undefined> {
  home ??= $.env.get('HOME').catch(() => undefined)
  return home
}

// Return true when a person started the prompt, false when Claude Code or another program did,
// and undefined when the event has no origin at all, as from an older Claude Code. Claude Code
// stamps the origin and no hook can change it, so the mod never needs the prompt's text. Every
// other kind is the machine: auto-continuation (a quota resume, a retry or a command's follow-up),
// unclassified (no provenance, which Claude Code never presumes is human), a task notification, a
// schedule, another session or agent, a channel, a coordinator, an observer, a plugin, even one
// that says asUser, and any kind the mod doesn't know. A hidden prompt (isMeta) never counts.
function fromPerson(e: PromptSubmitInput): boolean | undefined {
  const kind = e.origin?.kind
  if (typeof kind !== 'string') return undefined
  return PERSON_ORIGINS.has(kind) && e.isMeta !== true
}

// Return the Claude Code version, or undefined. The promise never rejects.
// The mod waits at most VERSION_WAIT_MS for a read. A read that does not settle in that time
// stays open, and the next usage line waits for the same read again. So a read that never settles
// never stops a usage line. A rejection gives no version, and the next usage line reads again.
// An older engine build can lack $.session.version. Then the call throws at once. The read starts
// in a promise step, so that throw is a rejection too and the line goes out without a version.
async function readVersion($: EngineInterface): Promise<string | undefined> {
  if (claudeVersion !== undefined) return claudeVersion
  versionRead ??= Promise.resolve()
    .then(() => $.session.version())
    .then(result => {
      if (typeof result.version === 'string') claudeVersion = result.version
    })
    .catch(() => {})
    .finally(() => {
      versionRead = undefined
    })
  await Promise.race([versionRead, $.clock.sleep(VERSION_WAIT_MS).catch(() => {})])
  return claudeVersion
}

// Send one line. The promise never rejects.
// At MAX_IN_FLIGHT sends that have not settled, the mod drops the line and returns at once.
// When data is a function, send gives it the session ID of the line, and undefined sends nothing.
async function send(
  $: EngineInterface,
  kind: Kind,
  data: Data | ((sid: string) => Data | undefined) = {},
  sid?: string,
) {
  if (inFlight >= MAX_IN_FLIGHT) return
  inFlight++
  const at = Date.now()
  const order = ++seq
  try {
    const dir = await readHome($)
    if (!dir) return
    const id = sid ?? (await $.session.id())
    const fields = typeof data === 'function' ? data(id) : data
    if (fields === undefined) return
    await $.http.fetch(URL, {
      body: JSON.stringify({ at, kind, seq: order, sid: id, v: VERSION, ...fields }),
      headers: { 'content-type': 'application/json' },
      method: 'POST',
      socketPath: `${dir}${SOCKET}`,
    })
  } catch {
    // Bifrost is not open, or the socket does not answer. Show nothing.
  } finally {
    inFlight--
  }
}

// Do something later. A Claude Code with no clock just doesn't get it done.
function later($: EngineInterface, delay: number, work: () => void) {
  quietly(() => {
    $.clock.after(delay, () => void quietly(work))
  })
}

// Send what the session does now, at once. While one such line is on its way the next waits for
// it, so a Bifrost that hangs costs one connection and not one for each tool. The promise never
// rejects.
async function sendDoing($: EngineInterface) {
  if (isDoingInFlight) {
    nextDoing = 'now'
    return
  }
  isDoingInFlight = true
  nextDoing = undefined
  doingSentAt = Date.now()
  const session = doing
  const now = quietly(snapshot)
  // A line that a /clear overtakes would have the old session's news under the new session's ID.
  await send($, 'doing', () => (now !== undefined && session === doing ? { now } : undefined))
  isDoingInFlight = false
  const next = nextDoing as typeof nextDoing
  nextDoing = undefined
  if (next === 'now') void sendDoing($)
  else if (next === 'soon') sendDoingSoon($)
}

// Send it once DOING_GAP_MS has passed since the last one. Changes in the meantime go together.
function sendDoingSoon($: EngineInterface) {
  if (nextDoing !== undefined) return
  if (isDoingInFlight) {
    nextDoing = 'soon'
    return
  }
  const wait = doingSentAt + DOING_GAP_MS - Date.now()
  if (wait <= 0) {
    void sendDoing($)
    return
  }
  nextDoing = 'soon'
  later($, wait, () => {
    if (nextDoing === undefined || isDoingInFlight) return
    nextDoing = undefined
    void sendDoing($)
  })
}

const toolLine = (tool: Tool | undefined) =>
  tool && { arg: tool.arg, name: tool.name, since: tool.since }

// The newest call that still runs, of one agent or of the main one.
function latestTool(agent: string | undefined): Tool | undefined {
  let latest: Tool | undefined
  for (const [id, tool] of doing.tools) {
    if (tool.agent !== agent || doing.undecided.has(id) || doing.questions.has(id)) continue
    if (latest === undefined || tool.since >= latest.since) latest = tool
  }
  return latest
}

// What the session waits for. A call only counts while a prompt is open, as auto mode settles
// others by itself. With two of them nothing says which one the prompt is about, so none is named.
function asked() {
  const questions = [...doing.questions.values()]
  const calls = doing.status === 'waiting' ? [...doing.undecided.values()] : []
  if (questions.length + calls.length > 1) return { several: true }
  if (questions[0] !== undefined) return { questions: questions[0] }
  if (calls[0] !== undefined) return { agent: calls[0].agent, ...toolLine(calls[0]) }
  return undefined
}

function snapshot(): Data {
  const all = [...doing.agents.values()]
  const running = all.filter(agent => agent.end === undefined).slice(-RUNNING_MAX)
  const ended = all
    .filter(agent => agent.end !== undefined)
    .sort((a, b) => (b.end ?? 0) - (a.end ?? 0))
    .slice(0, ENDED_MAX)
  const line = (agent: Agent, hasResult: boolean) => ({
    cwd: agent.cwd,
    earlier: agent.earlier || undefined,
    end: agent.end,
    id: agent.id,
    parent: agent.parent,
    result: hasResult ? agent.result : undefined,
    seen: agent.seen,
    start: agent.start,
    state: agent.state,
    task: agent.task,
    tool: agent.end === undefined ? toolLine(latestTool(agent.id)) : undefined,
    type: agent.type,
  })
  const build = (results: number, endedMax: number, runningMax: number) => ({
    agents: [
      // slice(-0) would be the whole list.
      ...(runningMax === 0 ? [] : running.slice(-runningMax)).map(agent => line(agent, false)),
      ...ended.slice(0, endedMax).map((agent, index) => line(agent, index < results)),
    ],
    ask: asked(),
    // With calls still to be decided a prompt can be open, whatever the status says.
    asks: doing.undecided.size + doing.questions.size,
    end: doing.end,
    seen: doing.seen,
    shells: [...doing.shells.values()].slice(-10).map(shell => shell.command),
    status: doing.status,
    tool: doing.turn === undefined ? undefined : toolLine(latestTool(undefined)),
    turn: doing.turn,
    waitingFor: doing.waitingFor,
  })
  const sizes: [number, number, number][] = [
    [RESULTS_MAX, ENDED_MAX, RUNNING_MAX],
    [0, ENDED_MAX, RUNNING_MAX],
    [0, 10, RUNNING_MAX],
    [0, 0, 20],
  ]
  for (const size of sizes) {
    const data = build(...size)
    if (byteLength(JSON.stringify(data)) <= DOING_BYTES_MAX) return data
  }
  return { ...build(0, 0, 0), ask: undefined, shells: [] }
}

function byteLength(text: string): number {
  let bytes = text.length
  for (let index = 0; index < text.length; index++) {
    const unit = text.charCodeAt(index)
    if (unit > 0x7f) bytes += unit > 0x7ff ? 2 : 1
  }
  return bytes
}

// The command of a shell tool or the path of a file tool, or nothing for any other.
function argument(tool: string, input: unknown): string | undefined {
  if (typeof input !== 'object' || input === null) return undefined
  const fields = input as Record<string, unknown>
  switch (tool) {
    case 'Bash':
    case 'PowerShell':
      return cutWords(fields.command, COMMAND_MAX)
    case 'Edit':
    case 'MultiEdit':
    case 'NotebookEdit':
    case 'Read':
    case 'Write':
      return wholePath(
        [fields.file_path, fields.notebook_path].find(path => typeof path === 'string') as
          | string
          | undefined,
      )
    default:
      return undefined
  }
}

const known = (value: unknown, max = TEXT_MAX) =>
  typeof value === 'string' && value !== '' ? cutWords(value, max) : undefined

// The agent with this ID, made now if this is the first the mod hears of it.
function agentOf(id: string): Agent {
  let agent = doing.agents.get(id)
  if (agent === undefined) {
    const now = Date.now()
    agent = { earlier: 0, id: id.slice(0, ID_MAX), seen: now, start: now, state: 'running' }
    doing.agents.set(id, agent)
    forgetOldAgents()
  }
  return agent
}

// Keep no more ended agents than a line can have, the newest ones, and no more than AGENTS_MAX of
// any kind, however many a workflow starts.
function forgetOldAgents() {
  for (const id of doing.agents.keys()) {
    if (doing.agents.size <= AGENTS_MAX) break
    doing.agents.delete(id)
  }
  const ended = [...doing.agents].filter(([, agent]) => agent.end !== undefined)
  if (ended.length <= ENDED_MAX) return
  ended.sort(([, a], [, b]) => (a.end ?? 0) - (b.end ?? 0))
  for (const [id] of ended.slice(0, ended.length - ENDED_MAX)) doing.agents.delete(id)
}

// It runs, for the first time or again.
function begin(agent: Agent) {
  const now = Date.now()
  if (agent.end !== undefined) {
    agent.earlier += Math.max(0, agent.end - agent.start)
    agent.start = now
    agent.end = undefined
    agent.result = undefined
  }
  agent.turnEnd = undefined
  agent.state = 'running'
  agent.seen = now
}

function end(agent: Agent, state: 'finished' | 'failed' | 'stopped', at: number, text?: string) {
  if (agent.end !== undefined) return
  agent.end = Math.max(agent.start, at)
  agent.state = state
  agent.result = cutWords(text, RESULT_MAX, 'end')
  agent.turnEnd = undefined
  for (const [id, tool] of doing.tools) if (tool.agent === agent.id) doing.tools.delete(id)
  for (const [id, tool] of doing.undecided) if (tool.agent === agent.id) doing.undecided.delete(id)
}

function endOfTurn(reason: unknown): 'finished' | 'failed' | 'stopped' {
  return reason === 'answer' ? 'finished' : reason === 'aborted' ? 'stopped' : 'failed'
}

function runningAgents(): Agent[] {
  return [...doing.agents.values()].filter(agent => agent.state === 'running')
}

// Put the agents right from the session's own list, a moment from now. An end that never came
// would otherwise leave an agent running for ever, and a mod that loads late knows no parents.
function correctSoon($: EngineInterface, delay = CORRECT_DELAY_MS) {
  if (isCorrecting) return
  isCorrecting = true
  let isPlanned = false
  quietly(() => {
    $.clock.after(delay, () => void correct($))
    isPlanned = true
  })
  if (!isPlanned) isCorrecting = false
}

async function correct($: EngineInterface) {
  const asked = Date.now()
  const session = doing
  let list: AgentInfo[] | undefined
  try {
    list = await Promise.race([$.agent.list(), $.clock.sleep(LIST_WAIT_MS).then(() => undefined)])
  } catch {
    // An older Claude Code has no list, so the events have to do.
  }
  isCorrecting = false
  // A /clear in the meantime started over.
  if (session !== doing) return
  const isChanged = quietly(() => applyList(list, asked))
  if (isChanged) void sendDoing($)
}

// True when an agent changed.
function applyList(list: AgentInfo[] | undefined, asked: number): boolean {
  const before = JSON.stringify([...doing.agents.values()])
  const listed = new Map((Array.isArray(list) ? list : []).map(info => [info.id, info]))
  for (const [id, info] of listed) {
    const isRunning = ['pending', 'running', 'waiting'].includes(info.status)
    if (!isRunning && !doing.agents.has(id)) continue
    const isNew = !doing.agents.has(id)
    const agent = agentOf(id)
    if (isNew && Number.isFinite(info.startTime) && info.startTime > 0) agent.start = info.startTime
    agent.parent ??= known(info.parentId, ID_MAX)
    agent.task ??= known(info.description)
    agent.type ??= known(info.type)
    agent.cwd ??= wholePath(info.cwd)
    if (info.kind === 'in_process_teammate') agent.isEndOfTurnTheEnd = true
    if (agent.end !== undefined) continue
    if (isRunning) agent.state = 'running'
    else if (agent.start < asked - YOUNG_AGENT_MS || agent.turnEnd !== undefined) {
      const state =
        info.status === 'failed' ? 'failed' : info.status === 'killed' ? 'stopped' : 'finished'
      end(agent, state, agent.turnEnd?.at ?? asked, agent.turnEnd?.text)
    }
  }
  for (const agent of doing.agents.values()) {
    if (agent.end !== undefined || listed.has(agent.id)) continue
    if (agent.turnEnd !== undefined && agent.turnEnd.at < asked) {
      end(agent, agent.turnEnd.state, agent.turnEnd.at, agent.turnEnd.text)
    } else if (
      Array.isArray(list) &&
      !agent.isEndOfTurnTheEnd &&
      agent.seen < asked - YOUNG_AGENT_MS
    ) {
      agent.state = 'lost'
    }
  }
  return JSON.stringify([...doing.agents.values()]) !== before
}

// Send the model, the context, the cost and the rate limits. The promise never rejects.
// Without figures, the mod reads them from $.session.usage().
// The line also has the Claude Code version and the values of the newest classic.Stop input of
// its session, when the mod knows them. The values come from the session ID of the line.
async function sendUsage($: EngineInterface, figures?: Figures) {
  // The line would be dropped. So do not read the usage.
  if (inFlight >= MAX_IN_FLIGHT) return
  try {
    const [model, usage, version] = await Promise.all([
      $.session.model().catch(() => undefined),
      figures ?? $.session.usage(),
      readVersion($),
    ])
    const { percent, tokens, window } = usage.context
    const rateLimits = usage.rateLimits.map(limit => ({
      kind: cut(limit.kind),
      percentUsed: limit.percentUsed,
      resetsAt: cutKnown(limit.resetsAt),
    }))
    await send($, 'usage', sid => {
      const kept = details.get(sid) ?? {}
      return {
        context: { percent, tokens, window },
        costUsd: usage.cost?.usd,
        effort: cutKnown(kept.effort),
        model: cutKnown(model),
        permissionMode: cutKnown(kept.permissionMode),
        rateLimits,
        transcriptPath: wholePath(kept.transcriptPath),
        version: cutKnown(version),
      }
    })
  } catch {
    // The engine gave no usage. Send nothing.
  }
}

// The words of the questions, with the names of their choices.
function questionsOf(input: unknown): { text: string; choices: string[] }[] {
  const list = (input as { questions?: unknown }).questions
  if (!Array.isArray(list)) return []
  return list.slice(0, 4).flatMap(item => {
    const text = known(item?.question, QUESTION_MAX)
    if (text === undefined) return []
    const options = Array.isArray(item.options) ? item.options : []
    const choices = options.slice(0, 10).flatMap((option: { label?: unknown }) => {
      const label = known(option?.label)
      return label === undefined ? [] : [label]
    })
    return [{ choices, text }]
  })
}

// The commands that still run in the background, from the list classic.Stop has.
function keepShells(tasks: unknown) {
  if (!Array.isArray(tasks)) return
  const shells: Doing['shells'] = new Map()
  for (const task of tasks) {
    const command = known(task?.command, COMMAND_MAX)
    if (task?.type !== 'shell' || typeof task.id !== 'string' || command === undefined) continue
    shells.set(task.id, { command, since: doing.shells.get(task.id)?.since ?? Date.now() })
  }
  doing.shells = shells
  doing.isShellListKnown = true
}

// The limits of a plan. Any other kind that Claude Code has is left out, as spend_limit is about
// money, and so is one that Claude Code doesn't know, as some plans only have one of the two.
const LIMITS = { five_hour: '5-hour limit', seven_day: '7-day limit' }
const LIMITS_TOOL = 'limits_left'
const LIMITS_CALL = `mcp__bifrost-live__${LIMITS_TOOL}`

// Give the session a tool that says how full the limits are, before its first turn. It stays behind
// ToolSearch, so a session that never asks only pays for its name. Without it nothing else changes.
async function offerLimits($: EngineInterface) {
  try {
    await $.tool.register({
      description:
        "Says how full the 5-hour and 7-day limits of the user's plan are, and when they reset.",
      name: LIMITS_TOOL,
      whenToUse:
        "When asked how much of the plan's limits is left, or before starting several agents or " +
        'hours of work.',
    })
  } catch {
    // An older Claude Code doesn't take it.
  }
}

// What the tool answers, from what Claude Code knows by itself: numbers and times, with no advice
// and never a cost. Nothing of it goes to Bifrost, so it's the same with Bifrost closed.
async function limitsLeft($: EngineInterface): Promise<string> {
  let limits: SessionUsage['rateLimits'] = []
  try {
    limits = (await $.session.usage()).rateLimits
  } catch {
    // Then neither is known.
  }
  const known = Object.entries(LIMITS).flatMap(([kind, name]) => {
    const text = quietly(() => fullness(limits, kind))
    return text === undefined ? [] : [`${name}: ${text}`]
  })
  return known.join('\n') || 'not known'
}

function fullness(limits: SessionUsage['rateLimits'], kind: string): string | undefined {
  const limit = limits.find(limit => limit.kind === kind)
  if (limit === undefined || !Number.isFinite(limit.percentUsed)) return undefined
  const reset = Date.parse(limit.resetsAt ?? '')
  if (Number.isNaN(reset)) return `${limit.percentUsed}% used`
  const minutes = Math.max(0, Math.round((reset - Date.now()) / 60_000))
  const [days, hours] = [Math.floor(minutes / 1440), Math.floor(minutes / 60) % 24]
  const wait = [days && `${days} d`, hours && `${hours} h`, `${minutes % 60} min`]
  const time = new Date(reset).toISOString()
  return `${limit.percentUsed}% used, resets in ${wait.filter(Boolean).join(' ')} (${time})`
}

// Every hook hands its event on unchanged, and waits for nothing but the session itself. The one
// call that it answers is the one of its own tool.
export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await offerLimits($)
    const result = await next(e)
    void send($, 'session.start')
    void sendUsage($)
    correctSoon($, 0)
    let beats = 0
    $.clock.every(HEARTBEAT_MS, () => {
      void sendUsage($)
      void sendDoing($)
      // Once a minute, while an agent runs.
      if (++beats % 2 === 0 && [...doing.agents.values()].some(agent => agent.end === undefined)) {
        correctSoon($, 0)
      }
    })
    return result
  }).catch((_, e, next) => next(e))

  // This is the only hook that waits for its send. It waits for at most END_WAIT_MS.
  on('session.end', async ($, e, next) => {
    // The values of the ending session go away before any other step.
    details.delete(e.sessionId)
    doing = nothing()
    const result = await next(e)
    await Promise.race([
      send($, 'session.end', { reason: cut(e.reason) }, e.sessionId),
      $.clock.sleep(END_WAIT_MS).catch(() => {}),
    ])
    // After /clear, the same process runs the new session. No session.start comes for it.
    if (e.reason === 'clear') {
      later($, CLEAR_USAGE_DELAY_MS, () => void sendUsage($))
      correctSoon($, CLEAR_USAGE_DELAY_MS)
    }
    return result
  }).catch((_, e, next) => next(e))

  on('turn.start', ($, e, next) => {
    quietly(() => {
      const now = Date.now()
      if (e.agentId === undefined) {
        doing.turn = now
        doing.end = undefined
        doing.seen = now
        doing.isShellListKnown = false
        return
      }
      begin(agentOf(e.agentId))
      void sendDoing($)
      correctSoon($)
    })
    if (e.agentId === undefined) void send($, 'turn.start', { now: quietly(snapshot) })
    return next(e)
  }).catch((_, e, next) => next(e))

  // Tell Bifrost whether a person started the prompt, as it only notifies a finished turn after
  // one. The line holds no text of the prompt. With no origin there's no line, so a Claude Code
  // that stamps no origins keeps the old rule of notifying every finished turn.
  on('prompt.submit', ($, e, next) => {
    const person = fromPerson(e)
    if (person !== undefined) void send($, 'prompt', { person })
    quietly(() => {
      // Claude Code's own note that a background command has ended. The mod only takes the ID.
      if (e.origin?.kind === 'task-notification' && typeof e.text === 'string') {
        for (const [, id] of e.text.matchAll(/<task-id>([^<]{1,100})<\/task-id>/g)) {
          doing.shells.delete(id.trim())
        }
      }
    })
    return next(e)
  }).catch((_, e, next) => next(e))

  on('turn.complete', ($, e, next) => {
    if (e.agentId !== undefined) {
      const id = e.agentId
      quietly(() => {
        const now = Date.now()
        const agent = agentOf(id)
        agent.seen = now
        const state = endOfTurn(e.reason)
        // Any other agent may still wait for agents of its own, so its report or the list says
        // when it has ended.
        if (agent.isEndOfTurnTheEnd) end(agent, state, now, e.answer)
        else if (agent.end === undefined) agent.turnEnd = { at: now, state, text: e.answer }
        void sendDoing($)
        correctSoon($)
      })
      return next(e)
    }
    quietly(() => {
      const now = Date.now()
      const start = doing.turn ?? now
      doing.turn = undefined
      doing.end = { at: now, reason: cut(e.reason) }
      doing.seen = now
      // Without the list of classic.Stop the mod can miss the end of a command, so it only names
      // the ones of this turn.
      for (const [task, shell] of doing.shells) {
        if (!doing.isShellListKnown && shell.since < start) doing.shells.delete(task)
      }
      // No call or question of the main agent outlives its turn, even if its end never came, and
      // a call whose start the mod never heard, as it loaded later, has no end either.
      doing.questions.clear()
      for (const [id, tool] of doing.tools) if (tool.agent === undefined) doing.tools.delete(id)
      for (const id of doing.undecided.keys()) {
        if (!doing.tools.has(id)) doing.undecided.delete(id)
      }
    })
    void send($, 'turn.complete', {
      answer: cut(e.answer, ANSWER_MAX),
      // A question to the person stands at the end of an answer, so a long one brings both.
      answerEnd: quietly(() =>
        e.answer.length > ANSWER_MAX ? cutWords(e.answer, ANSWER_MAX / 2, 'end') : undefined,
      ),
      now: quietly(snapshot),
      reason: cut(e.reason),
    })
    later($, USAGE_DELAY_MS, () => void sendUsage($))
    return next(e)
  }).catch((_, e, next) => next(e))

  // The lines ask and tool.done are for the main agent's tools only, like its turns. A subagent's
  // would put the row back to work while the session still waits on you, for example at a
  // permission prompt. What a subagent runs is only in the doing line.
  on('tool.call', async ($, e, next) => {
    // Claude Code asks nobody about a call that's answered here.
    if (e.tool === LIMITS_CALL) return { result: await limitsLeft($) }
    const id = e.tool_use_id || `unnamed-${++unnamed}`
    const isQuestion = e.agentId === undefined && e.tool === 'AskUserQuestion'
    quietly(() => {
      const now = Date.now()
      const agent = e.agentId
      doing.tools.set(id, { agent, arg: argument(e.tool, e), name: cut(e.tool), since: now })
      if (agent === undefined) doing.seen = now
      else agentOf(agent).seen = now
      if (isQuestion) doing.questions.set(id, questionsOf(e))
      else sendDoingSoon($)
    })
    if (isQuestion) void send($, 'ask', { now: quietly(snapshot) })
    let result: Awaited<ReturnType<typeof next>> | undefined
    try {
      result = await next(e)
      if (e.agentId === undefined) void send($, 'tool.done', { tool: cut(e.tool) })
      return result
    } finally {
      quietly(() => {
        const now = Date.now()
        const wasAsked = doing.questions.delete(id) || doing.undecided.delete(id)
        doing.tools.delete(id)
        if (e.agentId === undefined) {
          doing.seen = now
          const shell = (result?.result as { backgroundTaskId?: unknown } | undefined)
            ?.backgroundTaskId
          const command = argument(e.tool, e)
          if (typeof shell === 'string' && e.tool === 'Bash' && command !== undefined) {
            doing.shells.set(shell, { command, since: now })
          }
          if (e.tool === 'TaskStop' && result?.isError !== true) {
            doing.shells.delete(String((e as { task_id?: unknown }).task_id))
          }
        } else {
          const agent = doing.agents.get(e.agentId)
          if (agent !== undefined) agent.seen = now
        }
        if (wasAsked) void sendDoing($)
        else sendDoingSoon($)
      })
    }
  }).catch((_, e, next) => next(e))

  // Claude Code decides about each call here, before a prompt opens. Only one that it says to ask
  // about can be what a prompt is about. A question to the person has its own words.
  on('tool.check', async ($, e, next) => {
    const verdict = await next(e)
    quietly(() => {
      if (verdict.decision !== 'ask' || e.tool_use_id === undefined) return
      if (e.tool === 'AskUserQuestion') return
      const tool = { agent: e.agentId, arg: argument(e.tool, e.input), name: cut(e.tool) }
      doing.undecided.set(e.tool_use_id, { ...tool, since: Date.now() })
      if (doing.status === 'waiting') void sendDoing($)
    })
    return verdict
  }).catch((_, e, next) => next(e))

  // The call was allowed and runs now, so nobody is asked about it any more.
  on('tool.run', ($, e, next) => {
    quietly(() => {
      const id = e.tool_use_id
      if (id === undefined || !doing.undecided.delete(id)) return
      const tool = doing.tools.get(id)
      if (tool !== undefined) tool.since = Date.now()
      void sendDoing($)
    })
    return next(e)
  }).catch((_, e, next) => next(e))

  on('session.state', ($, e, next) => {
    quietly(() => {
      doing.status = cut(e.status)
      doing.waitingFor = known(e.waitingFor)
      void sendDoing($)
      if (e.status === 'idle' && runningAgents().length > 0) correctSoon($)
    })
    return next(e)
  }).catch((_, e, next) => next(e))

  on('agent.spawn', async ($, e, next) => {
    const asked = Date.now()
    const result = await next(e)
    quietly(() => {
      if (typeof result.agentId !== 'string') return
      const agent = agentOf(result.agentId)
      // Its first turn can start before this answer comes.
      if (e.resume !== undefined && agent.start < asked) begin(agent)
      agent.parent ??= known(e.parentAgentId, ID_MAX)
      agent.task ??= known(e.description)
      agent.type ??= known(e.subagentType)
      agent.cwd ??= wholePath(e.cwd)
      if (e.workflow !== undefined || e.isTeammate) agent.isEndOfTurnTheEnd = true
      void sendDoing($)
      correctSoon($)
    })
    return result
  }).catch((_, e, next) => next(e))

  on('agent.report', ($, e, next) => {
    quietly(() => {
      const agent = agentOf(e.agentId)
      agent.parent ??= known(e.parentAgentId, ID_MAX)
      agent.type ??= known(e.subagentType)
      const state =
        e.status === 'completed' ? 'finished' : e.status === 'failed' ? 'failed' : 'stopped'
      end(agent, state, agent.turnEnd?.at ?? Date.now(), e.text)
      void sendDoing($)
      correctSoon($)
    })
    return next(e)
  }).catch((_, e, next) => next(e))

  on('session.measure', ($, e, next) => {
    void sendUsage($, e)
    return next(e)
  }).catch((_, e, next) => next(e))

  // A Team or Enterprise login and a managed Mac skip the three classic hooks. The box of a prompt
  // comes from session.state there, and the hooks stay for what nothing else says: the reason of an
  // error, the effort, the permission mode and the commands in the background. They're no fallback
  // for an older Claude Code, as it refuses this whole file for one event name it doesn't know, so
  // Bifrost only copies the mod for a version that has them all.
  on('classic.PermissionRequest', ($, e, next) => {
    void send($, 'permission', { tool: cut(e.tool_name) })
    return next(e)
  }).catch((_, e, next) => next(e))

  on('classic.StopFailure', ($, e, next) => {
    const message = quietly(() => known(e.last_assistant_message ?? e.error_details, ERROR_MAX))
    void send($, 'stop.failure', { error: cut(e.error), message })
    return next(e)
  }).catch((_, e, next) => next(e))

  // Keep the effort, the permission mode and the transcript path for the next usage line of the
  // same session, and the background commands for the end of the turn. This hook sends nothing
  // and waits for nothing.
  on('classic.Stop', (_, e, next) => {
    quietly(() => {
      if (typeof e.session_id !== 'string') return
      const kept = details.get(e.session_id) ?? {}
      if (typeof e.effort?.level === 'string') kept.effort = e.effort.level
      if (typeof e.permission_mode === 'string') kept.permissionMode = e.permission_mode
      if (typeof e.transcript_path === 'string') kept.transcriptPath = e.transcript_path
      details.set(e.session_id, kept)
      keepShells(e.background_tasks)
    })
    return next(e)
  }).catch((_, e, next) => next(e))
}
