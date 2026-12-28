// The calls a module makes to Bifrost, typed. Each one goes through the host's __bifrostCall under
// its wire name, with only the args keys Bifrost takes, and rejects with a BifrostCallError when
// the host or Bifrost turns it down. Bifrost checks every call and every cap again whatever the
// module sends, so nothing here adds a power or relies on a check of its own.
//
// Before you change how a call is made, keep a module from the last release
// (docs/module-framework.md, "Keep a module from the last release").
import { cleanText } from '../text.ts'
import { bifrostDataCalls } from './generated/bifrost-data.ts'
import type { DiscussCard } from './generated/discuss.ts'
import { discussCalls } from './generated/discuss.ts'
import { refusalCodes } from './generated/index.ts'
import type { JobAnswer } from './generated/jobs.ts'
import { jobsCalls } from './generated/jobs.ts'
import { notifyCalls } from './generated/notify.ts'
import { slackCalls } from './generated/slack.ts'
import { storageCalls } from './generated/storage.ts'
import type { ModuleClient } from './module-client.ts'
import type { Host, Support } from './support.ts'
import { hostFrom, support, limits as told } from './support.ts'

// The answers of the calls that read Bifrost's data, which bifrost-data.json describes.
export type {
  Incident,
  ServiceLevel,
  ServiceStatus,
  Session,
  SessionState,
  Usage,
  UsageSource,
  UsageWindow,
} from './generated/bifrost-data.ts'
// A card the user can copy from when Bifrost shows a Discuss request, which discuss.json
// describes. It never goes with their prompt.
export type { DiscussCard } from './generated/discuss.ts'
// A job's answer, which jobs.json describes: a text job's or a JSON job's.
export type { JobAnswer, JobJSON, JobText } from './generated/jobs.ts'
// What the Slack calls give, which slack.json describes: a public channel the user chose, one
// message, whose text is in Slack's own markup for slackText to read, and a page of them. A page
// can hold fewer messages than were asked for, as Bifrost keeps each answer under the host's size
// cap, and pending can last a minute or more, as every Bifrost in a workspace shares Slack's
// budget. A user is who wrote a message, by name.
export type { SlackChannel, SlackMessage, SlackPage, SlackUser } from './generated/slack.ts'

/** Any value a call can carry, as JSON: no undefined, no Date and no functions. */
export type Json = null | boolean | number | string | Json[] | { [key: string]: Json }

// The codes a call can be refused with, which stay the same so a module can branch on them, and the
// caps on what a call sends and a module draws, as the Bifrost the module runs on gives them
// (readLimits), so a cap that's raised later is there for a module that's already built. The first
// four codes come from the host, the rest from Bifrost. no-sample-data only comes while Use sample
// data is on and sample-data.json has no answer for the call. slack-not-connected comes while Slack
// isn't connected, and channel-not-chosen for a channel the user hasn't chosen for the module.
// job-cap-reached means the module has used its own jobs for the day, and bifrost-job-cap-reached
// that every module together has used the day's cap for all of them. The caps are there for a
// module to size what it sends; a call past one is refused with bad-input, or storage-full for
// storage, rather than cut. Text counts UTF-16 units, as a string's length does.
export { refusalCodes }

/**
 * The caps on what a call sends and a module draws, as the Bifrost the module runs on has them.
 *
 * `callArgsBytes` is the most one call's args take as JSON, in UTF-8 bytes, whatever the call. It's
 * well under `storageBytes`, so one stored value stops at about 32 KiB, and a longer one is refused
 * with `call-too-large`. Keep a list that grows under a key for each day or item.
 */
// callArgsBytes is the module host's own cap (HostLimits), which no inventory gives yet, so it's
// written here and client.test.ts holds it to the harness's, which a test holds to the Swift. It
// stays at 32 KiB until the inventory carries the cap, as a module can't tell what an older Bifrost
// takes. So a host that's to take more needs the cap in its inventory first, with 32 KiB for a
// Bifrost that doesn't give one, and only then can this go up.
export const limits: typeof told & { readonly callArgsBytes: number } = Object.freeze({
  callArgsBytes: 32_768,
  ...told,
})

/** The codes Bifrost refuses a call with. They stay the same, so a module can branch on them. */
export type RefusalCode = (typeof refusalCodes)[number]

/**
 * Why Bifrost refused a call. Every call rejects with one, and it's what a hook's `error` holds.
 * Branch on `code`, which stays the same, as in `error.code === 'slack-not-connected'`, and write
 * the panel's words yourself, as `message` is for you to read in a log.
 */
export class BifrostCallError extends Error {
  /** What went wrong. A later Bifrost can add one, so have an answer for a code you don't know. */
  readonly code: RefusalCode | (string & {})

  constructor(code: string, message: string) {
    super(message)
    this.name = 'BifrostCallError'
    this.code = code
  }
}

/**
 * A module job, for `useModuleJob`'s `run` or `bifrost.job`. The whole call can be 32 KiB as JSON
 * (`limits.callArgsBytes`), and over that it's `call-too-large`. That's about 16,000 Cyrillic
 * characters or 10,900 Chinese or Japanese ones, so cut or split a long text in those.
 */
export interface JobRequest {
  /** What to do, in 1 to 8,000 units (`limits.jobPrompt`). */
  readonly prompt: string
  /** The text to do it to, up to 24,000 units (`limits.jobInput`). */
  readonly input?: string
  /** True for one JSON value back rather than text. Say in the prompt what shape you want. */
  readonly json?: boolean
}

/**
 * A Slack message for a `SourceLink` to open:
 * `{ channel, ts: message.ts, thread: message.threadTs }`.
 */
export interface SlackRef {
  /** The channel's id, which has to be one the user chose. */
  readonly channel: string
  /** The message's `ts`. */
  readonly ts: string
  /** The `ts` of the thread a reply is in. null counts as none. */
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
  return mended(sent)
}

// The args with U+FFFD for each lone surrogate, as cleanText has it in a text that's drawn. Slicing
// a text to a limit can leave half an emoji, which JSON.stringify writes as an escape Bifrost's
// decoder refuses, and the whole call with it. An escaped backslash is matched as one, so a text
// that only spells such an escape out stays as it is. What can't be JSON is left for the host to
// turn down.
function mended(sent: Record<string, Json>): Record<string, Json> {
  let json: string
  try {
    json = JSON.stringify(sent)
  } catch {
    return sent
  }
  const whole = json.replace(/\\(ud[89a-f]..|.)/g, (found, what: string) =>
    what.length > 1 ? '\u{FFFD}' : found,
  )
  return whole === json ? sent : JSON.parse(whole)
}

// Makes one call. The host is looked up each time, and anything that goes wrong, a missing host
// included, comes back as a rejection. An error with no code of its own counts as call-failed.
// index.ts doesn't hand it to authors, who get bifrost instead, but the tests build a fixture's
// calls on it.
export async function call<T>(
  name: string,
  given: Record<string, Json | undefined> = {},
): Promise<T> {
  try {
    if (host.__bifrostCall === undefined) {
      throw new Error(`Can't send ${name}. The module host is unavailable.`)
    }
    return (await host.__bifrostCall(name, args(given))) as T
  } catch (error) {
    const code = (error as { code?: unknown } | null | undefined)?.code
    throw new BifrostCallError(typeof code === 'string' ? code : 'call-failed', messageOf(error))
  }
}

// What went wrong, in words, whatever was thrown.
export const messageOf = (error: unknown) =>
  error instanceof Error ? error.message : String(error)

// The member key of a generated factory's calls, made into the one bifrost hands out by wrap when
// it's given, and spread onto bifrost only when the factory has it. So a member bifrost puts
// together by hand is there exactly when its generated call is, and optional in its type when that
// is, as the generated members are, and none can hand out a call the host lacks. index.ts doesn't
// hand it to authors, but the tests try it on a fixture's calls.
export function member<T extends object, K extends keyof T, V = T[K]>(
  calls: T,
  key: K,
  wrap?: (made: Exclude<T[K], undefined>) => V,
): { readonly [P in keyof Pick<T, K>]: V } {
  const made = calls[key]
  if (made === undefined) return {} as { readonly [P in keyof Pick<T, K>]: V }
  const value = wrap === undefined ? made : wrap(made as Exclude<T[K], undefined>)
  return { [key]: value } as { readonly [P in keyof Pick<T, K>]: V }
}

// The generated job, with overloads that say which answer a text job and a JSON job get.
function typedJob(made: (request: JobRequest) => Promise<JobAnswer>) {
  function job(request: JobRequest & { readonly json: true }): Promise<{ readonly json: Json }>
  function job(request: JobRequest & { readonly json?: false }): Promise<{ readonly text: string }>
  function job(request: JobRequest): Promise<JobAnswer>
  function job(request: JobRequest): Promise<JobAnswer> {
    return made(request)
  }
  return job
}

// A text for what Bifrost shows, on one line or in lines, without what it would refuse the whole
// call for, as cleanText has it in a text that's drawn. One from Slack can have a tab in it. What
// isn't a string at all goes as it is, for Bifrost to turn down.
const shown = (text: string, lines: boolean) =>
  typeof text === 'string' ? cleanText(text, lines) : text

// The generated notify with its texts cleaned. A body keeps its line breaks but takes no tabs.
const cleanNotify =
  (made: Notify['notify']): Notify['notify'] =>
  (title, body) =>
    made(
      shown(title, false),
      typeof body === 'string' ? cleanText(body, true).replaceAll('\t', ' ') : body,
    )

// The generated discuss with its texts cleaned. A card's text keeps line breaks and tabs.
const cleanDiscuss =
  (made: Discuss['discuss']): Discuss['discuss'] =>
  (title, cards) => {
    const clean = (card: DiscussCard) => ({
      ...card,
      label: shown(card.label, false),
      text: shown(card.text, true),
    })
    return made(shown(title, false), Array.isArray(cards) ? cards.map(clean) : cards)
  }

// What each generated factory hands out.
type BifrostData = ReturnType<typeof bifrostDataCalls>
type Discuss = ReturnType<typeof discussCalls>
type Jobs = ReturnType<typeof jobsCalls>
type Notify = ReturnType<typeof notifyCalls>

// bifrost's type, which module-client.ts hands authors as ModuleClient, and which the module
// compiler's declarations take every member they don't declare from. Each member's type is named
// here rather than left to be worked out from bifrostFor, as TypeScript drops the docs of one it
// works out, and an author's editor would show none. Each keeps the factory's own word on whether
// the call is always there.
export interface BifrostClient
  extends Readonly<Pick<Notify, 'notify'>>,
    Readonly<Pick<BifrostData, 'sessions' | 'usage' | 'serviceStatus'>>,
    Readonly<{ [member in keyof Pick<Jobs, 'job'>]: ReturnType<typeof typedJob> }>,
    Readonly<Pick<Discuss, 'discuss'>> {
  readonly storage: ReturnType<typeof storageCalls>
  readonly slack: ReturnType<typeof slackCalls>
  readonly host: Host
}

// Every call a module can make, as a host with the support given has it. Storage needs no
// permission; each of the others needs the one the manifest asks for and the user allowed, or
// it's refused with not-allowed. Each is in the framework baseline today, so each is always there.
// A call that comes after it will only be there when the host has it, whatever the user allowed, so
// a module tests for it before calling, and a member put together here is spread on in the same
// way, through member. index.ts hands authors bifrost, made from the host they run on, and the
// tests make it for any inventory.
export function bifrostFor(read: Support): BifrostClient {
  const bifrostData = bifrostDataCalls(call, read)
  return Object.freeze({
    // get gives the value stored under a key, or null, and set stores one, where null removes it.
    storage: storageCalls(call, read),
    // Needs notify. It resolves when Notifications are off in Settings too.
    ...member(notifyCalls(call, read), 'notify', cleanNotify),
    // Needs read-sessions.
    ...member(bifrostData, 'sessions'),
    // Needs read-usage. null until Bifrost has read any usage.
    ...member(bifrostData, 'usage'),
    // Needs read-service-status.
    ...member(bifrostData, 'serviceStatus'),
    // Needs llm-jobs. A job waits for the user's Refresh unless the module also has llm-jobs-auto.
    ...member(jobsCalls(call, read), 'job', typedJob),
    // Needs discuss. It resolves as soon as Bifrost has the request, before the user answers.
    ...member(discussCalls(call, read), 'discuss', cleanDiscuss),
    // Each needs slack-read and reads only the channels the user chose for the module, so any other
    // channel is refused with channel-not-chosen.
    slack: slackCalls(call, read),
    // What the Bifrost the module runs on has: revision(capability) gives its revision of one, such
    // as revision('slack'), or undefined when it doesn't have it.
    host: hostFrom(read),
  })
}

/**
 * Every call a module can make to Bifrost, such as `bifrost.sessions()`. A hook is usually easier
 * in a component, as it keeps the answer, the loading and the error: `useCall` for sessions, usage
 * and service status, `useSlack` for messages, `useStorage` for what the module saves,
 * `useModuleJob` for a job, `useDiscuss` and `useNotify`.
 *
 * Each call rejects with a `BifrostCallError` when Bifrost refuses it, so catch it. All but
 * `bifrost.storage` need a permission in bifrost-module.json that the user allowed, or it's
 * `not-allowed`. Any of them can be `too-fast`. A call from a later Bifrost is undefined on one
 * that hasn't got it, so test for it first.
 */
export const bifrost: ModuleClient = bifrostFor(support)
