// The calls a module makes to Bifrost, typed. Each one goes through the host's __bifrostCall under
// its wire name, with only the args keys Bifrost takes, and rejects with a BifrostCallError when
// the host or Bifrost turns it down. Bifrost checks every call and every cap again whatever the
// module sends, so nothing here adds a power or relies on a check of its own.

// Any value a call can carry, as JSON.
export type Json = null | boolean | number | string | Json[] | { [key: string]: Json }

// The codes a call can be refused with, which stay the same so a module can branch on them. The
// first four come from the host, the rest from Bifrost (CallRefusal). no-sample-data only comes
// while Use sample data is on and sample-data.json has no answer for the call. slack-not-connected
// comes while Slack isn't connected, and channel-not-chosen for a channel the user hasn't chosen
// for the module.
export const refusalCodes = [
  'too-many-calls',
  'call-too-large',
  'bad-call',
  'bad-answer',
  'module-off',
  'not-allowed',
  'unknown-call',
  'bad-input',
  'too-fast',
  'storage-full',
  'call-failed',
  'job-cap-reached',
  'job-cancelled',
  'job-timed-out',
  'job-failed',
  'job-not-json',
  'discuss-open',
  'discuss-too-soon',
  'not-available-yet',
  'no-sample-data',
  'slack-not-connected',
  'channel-not-chosen',
] as const

export type RefusalCode = (typeof refusalCodes)[number]

// A refused call. The message is for the author reading the console, not for the panel's user.
export class BifrostCallError extends Error {
  // A code from a newer Bifrost still comes through as it is.
  readonly code: RefusalCode | (string & {})

  constructor(code: string, message: string) {
    super(message)
    this.name = 'BifrostCallError'
    this.code = code
  }
}

// The caps Bifrost keeps on what a call sends (CallLimits.standard). Text counts UTF-16 units, as
// a string's length does. They're here for a module to size what it sends; a call past one is
// refused with bad-input, or storage-full for storage, rather than cut.
export const limits = Object.freeze({
  // A key is 1 to 64 of a-z, 0-9, ".", "_" and "-", and all the values together take up to 1 MiB
  // as JSON.
  storageKey: 64,
  storageBytes: 1_048_576,
  // A notification's title is on one line, and its body can have line breaks.
  notifyTitle: 80,
  notifyBody: 300,
  // A job's prompt can't be blank. Both are measured once Bifrost has taken out any hidden
  // characters, and the host's 32 KiB cap on a call's args still comes first.
  jobPrompt: 8_000,
  jobInput: 24_000,
  // A Discuss request's title and each card's label are on one line, and a card's text can have
  // line breaks and tabs.
  discussTitle: 80,
  discussCards: 8,
  discussLabel: 40,
  discussText: 4_000,
  // slack.history asks for 1 to slackHistory messages, and gets slackHistoryDefault when it leaves
  // limit out.
  slackHistory: 50,
  slackHistoryDefault: 30,
})

// One row of the session list, newest activity first, up to 200 of them.
export type SessionState = 'working' | 'needs-you' | 'error' | 'idle' | 'parked'
export interface Session {
  readonly branch: string | null
  readonly folder: string
  readonly name: string
  readonly state: SessionState
}

// Times are whole milliseconds since 1970.
export interface UsageWindow {
  readonly usedPercent: number
  readonly resetsAt: number | null
}
export interface Usage {
  readonly fiveHour: UsageWindow | null
  readonly sevenDay: UsageWindow | null
  // Where Bifrost read the usage: the account, or the sessions it runs.
  readonly source: 'account' | 'session'
  readonly updatedAt: number
}

export type ServiceLevel = 'none' | 'minor' | 'major' | 'critical' | 'maintenance' | 'unknown'
export interface Incident {
  readonly impact: ServiceLevel
  readonly name: string
  readonly startedAt: number | null
  readonly status: string
}
// One service Bifrost checks. since is when its level last changed and checkedAt when Bifrost
// last looked.
export interface ServiceStatus {
  readonly checkedAt: number | null
  readonly id: string
  readonly incidents: Incident[]
  readonly level: ServiceLevel
  readonly name: string
  readonly since: number | null
}

// A module job: a prompt, any input it works on, and json to ask for one JSON value back rather
// than text.
export interface JobRequest {
  readonly prompt: string
  readonly input?: string
  readonly json?: boolean
}
export type JobAnswer = { readonly text: string } | { readonly json: Json }

// A card the user can copy from when Bifrost shows a Discuss request. It never goes with their
// prompt.
export interface DiscussCard {
  readonly label: string
  readonly text: string
}

// A public Slack channel the user chose for the module, by its id and its name without the #.
export interface SlackChannel {
  readonly id: string
  readonly name: string
}

// One message. ts is its id in the channel, such as 1765101600.000100, user is its author's id or
// null for a message with no user, and threadTs is the ts of the thread it's in, which a thread's
// parent has too, or null outside a thread. text is in Slack's own markup, which slackText reads,
// with hidden characters taken out and cut at 4,000 UTF-16 units.
export interface SlackMessage {
  readonly ts: string
  readonly user: string | null
  readonly text: string
  readonly threadTs: string | null
  readonly replies: number
  readonly edited: boolean
}

// What slack.history and slack.thread give: the messages, fetchedAt for when Bifrost last read them
// from Slack (null before the first read and in sample mode), and pending while a read for them
// waits or runs. A page can hold fewer messages than were asked for, as Bifrost keeps each answer
// under the host's size cap, and pending can last a minute or more, as every Bifrost in a
// workspace shares Slack's budget.
export interface SlackPage {
  readonly messages: SlackMessage[]
  readonly fetchedAt: number | null
  readonly pending: boolean
}

// A Slack message for a SourceLink to open: its channel, its ts and, for a reply, the ts of the
// thread it's in. A null thread counts as none, so a message's threadTs can go in as it is.
export interface SlackRef {
  readonly channel: string
  readonly ts: string
  readonly thread?: string | null
}

type Call = (name: string, args: Record<string, Json>) => Promise<unknown>

const host = globalThis as typeof globalThis & { __bifrostCall?: Call }

// The args with the keys that were left out taken away, as Bifrost refuses a key it doesn't know
// and JSON has no undefined.
function args(given: Record<string, Json | undefined>): Record<string, Json> {
  const sent: Record<string, Json> = {}
  for (const [key, value] of Object.entries(given)) {
    if (value !== undefined) sent[key] = value
  }
  return sent
}

// Makes one call. The host is looked up each time, and anything that goes wrong, a missing host
// included, comes back as a rejection. An error with no code of its own counts as call-failed.
async function call<T>(name: string, given: Record<string, Json | undefined> = {}): Promise<T> {
  try {
    return (await host.__bifrostCall!(name, args(given))) as T
  } catch (error) {
    const code = (error as { code?: unknown } | null | undefined)?.code
    const message = error instanceof Error ? error.message : String(error)
    throw new BifrostCallError(typeof code === 'string' ? code : 'call-failed', message)
  }
}

const done = () => undefined

function job(request: JobRequest & { readonly json: true }): Promise<{ readonly json: Json }>
function job(request: JobRequest & { readonly json?: false }): Promise<{ readonly text: string }>
function job(request: JobRequest): Promise<JobAnswer>
function job(request: JobRequest): Promise<JobAnswer> {
  const { prompt, input, json } = request
  return call('llm.job', { prompt, input, json })
}

// Every call a module can make. Storage needs no permission; each of the others needs the one the
// manifest asks for and the user allowed, or it's refused with not-allowed.
export const bifrost = Object.freeze({
  storage: Object.freeze({
    // The stored value, or null when the key holds nothing.
    get: (key: string): Promise<Json> => call('storage.get', { key }),
    // A null value removes the key.
    set: (key: string, value: Json): Promise<void> =>
      call('storage.set', { key, value }).then(done),
  }),
  // Needs notify. It resolves when Notifications are off in Settings too.
  notify: (title: string, body?: string): Promise<void> =>
    call('notify', { title, body }).then(done),
  // Needs read-sessions.
  sessions: (): Promise<Session[]> => call('sessions.list'),
  // Needs read-usage. null until Bifrost has read any usage.
  usage: (): Promise<Usage | null> => call('usage.get'),
  // Needs read-service-status.
  serviceStatus: (): Promise<ServiceStatus[]> => call('serviceStatus.get'),
  // Needs llm-jobs. A job waits for the user's Refresh unless the module also has llm-jobs-auto.
  job,
  // Needs discuss. It resolves as soon as Bifrost has the request, before the user answers.
  discuss: (title: string, cards?: DiscussCard[]): Promise<void> =>
    call('discuss.request', { title, cards: cards as Json | undefined }).then(done),
  // Each needs slack-read and reads only the channels the user chose for the module, so any other
  // channel is refused with channel-not-chosen.
  slack: Object.freeze({
    // The chosen channels Slack still has, in the order the user chose them.
    channels: (): Promise<SlackChannel[]> => call('slack.channels'),
    // The channel's newest messages, newest first, up to limit of them.
    history: (channel: string, options?: { limit?: number }): Promise<SlackPage> =>
      call('slack.history', { channel, limit: options?.limit }),
    // A thread by its parent's ts: the parent, then its replies oldest first. Bifrost only reads a
    // thread whose parent it has seen in the channel's history, and refuses any other with
    // bad-input.
    thread: (channel: string, ts: string): Promise<SlackPage> =>
      call('slack.thread', { channel, ts }),
    // The name of someone who wrote or was mentioned in a chosen channel, or null.
    user: (id: string): Promise<{ readonly id: string; readonly name: string } | null> =>
      call('slack.user', { id }),
  }),
})
