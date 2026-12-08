// The calls a module makes to Bifrost, typed. Each one goes through the host's __bifrostCall under
// its wire name, with only the args keys Bifrost takes, and rejects with a BifrostCallError when
// the host or Bifrost turns it down. Bifrost checks every call and every cap again whatever the
// module sends, so nothing here adds a power or relies on a check of its own.

// Any value a call can carry, as JSON.
export type Json = null | boolean | number | string | Json[] | { [key: string]: Json }

// The codes a call can be refused with, which stay the same so a module can branch on them. The
// first four come from the host, the rest from Bifrost (CallRefusal). no-sample-data only comes
// while Use sample data is on and sample-data.json has no answer for the call.
export type RefusalCode =
  | 'too-many-calls'
  | 'call-too-large'
  | 'bad-call'
  | 'bad-answer'
  | 'module-off'
  | 'not-allowed'
  | 'unknown-call'
  | 'bad-input'
  | 'too-fast'
  | 'storage-full'
  | 'call-failed'
  | 'job-cap-reached'
  | 'job-cancelled'
  | 'job-timed-out'
  | 'job-failed'
  | 'job-not-json'
  | 'discuss-open'
  | 'discuss-too-soon'
  | 'not-available-yet'
  | 'no-sample-data'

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
})
