// Answers a module's calls the way Bifrost does while Use sample data is on (SampleServices.swift),
// so a test can run a module against its own sample-data.json. Storage lives in memory, starting
// from the sample's values and keeping the real storage's cap, a notification and a Discuss request
// only go to the log, and the calls that read Bifrost's data get the sample's answer or are turned
// down with no-sample-data. Each call is read first as Bifrost reads it, so args it would turn down
// are turned down here too. runModule checks the module's permissions before a call gets here, as
// Bifrost does, and Bifrost also checks how fast it calls, which these answers don't.
//
// The channels the sample's slack.channels lists are the ones the module counts as having chosen,
// unless the run names others, and a page was never read from Slack, so its fetchedAt is null and
// it's never pending. Bifrost would never send a sample run an update.
import { Buffer } from 'node:buffer'

import type { PermissionId } from '../build/manifest.ts'
import {
  checkSampleData,
  sampleChannels,
  sampleHistory,
  sampleThreads,
  sampleUsers,
  threadKey,
} from '../build/sample-data.ts'
import { BifrostCallError, limits } from '../client/calls.ts'
import type { Json, SlackMessage } from '../client/calls.ts'
import { channelOf, parseCall } from './call-args.ts'

// Somewhere for an answer to write a line to the run's log, as Bifrost writes one to its Event
// log, and the Slack channels the run says the user chose for the module, when it names any
// (RunOptions.slackChannels).
export interface AnswerContext {
  log(text: string): void
  readonly slackChannels?: readonly string[]
}

// Bifrost's side of a module's calls in a test: the answer to one call, or a throw of {code,
// message}, such as a BifrostCallError, to turn it down with that code.
export type Answer = (name: string, args: Json, context?: AnswerContext) => Json | Promise<Json>

// The texts Bifrost turns a call down with (CallRefusal.message), for the codes these answers use,
// and slack-not-connected, for a test's own answer to stand for Slack being disconnected.
export const refusalTexts = Object.freeze({
  'not-allowed': "This module doesn't have the permission this call needs.",
  'unknown-call': "Bifrost doesn't know this call.",
  'bad-input': "This call's args aren't in the shape it needs.",
  'storage-full': "This module's storage can't go over 1 MB.",
  'discuss-too-soon': 'Wait a moment before you ask again.',
  'no-sample-data': 'sample-data.json has no answer for this call.',
  'slack-not-connected':
    "Slack isn't connected, so ask the user to connect it in Settings > Modules.",
  'channel-not-chosen': "The user hasn't chosen this channel for this module.",
})

type Refusal = keyof typeof refusalTexts

function refuse(code: Refusal): never {
  throw new BifrostCallError(code, refusalTexts[code])
}

// The permission each call needs, and null for storage, which needs none, as a module only ever
// reaches its own (ModuleCall.Name.permission).
export const callPermissions = Object.freeze({
  'storage.get': null,
  'storage.set': null,
  notify: 'notify',
  'sessions.list': 'read-sessions',
  'usage.get': 'read-usage',
  'serviceStatus.get': 'read-service-status',
  'llm.job': 'llm-jobs',
  'discuss.request': 'discuss',
  'slack.channels': 'slack-read',
  'slack.history': 'slack-read',
  'slack.thread': 'slack-read',
  'slack.user': 'slack-read',
} satisfies Record<string, PermissionId | null>)

// The permission a call needs, or null for one that needs none or a name Bifrost doesn't know,
// which is turned down as unknown-call instead.
export function permissionFor(name: string): PermissionId | null {
  return Object.hasOwn(callPermissions, name)
    ? callPermissions[name as keyof typeof callPermissions]
    : null
}

// A sample run waits this long after one Discuss request before it takes the next, in ms
// (CallLimits.standard.discussCooldown).
export const discussWait = 5_000

type JsonObject = { [key: string]: Json }

// Answers calls from the sample, which is sample-data.json as JSON.parse gives it. It keeps its
// storage and the time of the last Discuss request between calls, so a run needs one of its own.
// A sample Bifrost wouldn't take throws a SampleDataError with Bifrost's text, as the build does,
// such as a null answer for sessions.list, where only usage.get can answer null.
export function sampleAnswers(sample: unknown): Answer {
  checkSampleData(sample)
  const copy = structuredClone(sample) as JsonObject
  const calls = (copy.calls ?? {}) as JsonObject
  const job = (calls['llm.job'] ?? {}) as JsonObject
  const storage = new SampleStorage((copy.storage ?? {}) as JsonObject)
  let lastDiscuss: number | null = null
  // Slack's answers as Bifrost reads them, or null when the sample has none.
  const slack = <T>(key: string, read: (value: unknown) => T | null): T | null =>
    Object.hasOwn(calls, key) ? read(calls[key]) : null
  const channels = slack('slack.channels', sampleChannels)
  const history = slack('slack.history', sampleHistory)
  const threads = slack('slack.thread', sampleThreads)
  const users = slack('slack.user', sampleUsers)

  // The call's answer from the sample, or no-sample-data when the sample has none, where a null
  // the sample gives, such as usage.get's, is an answer.
  const answer = (from: JsonObject, key: string): Json =>
    Object.hasOwn(from, key) ? (from[key] as Json) : refuse('no-sample-data')
  // The messages under the key, or no-sample-data when the sample has none for it.
  const messages = (from: Record<string, SlackMessage[]> | null, key: string) =>
    from !== null && Object.hasOwn(from, key) ? (from[key] ?? []) : refuse('no-sample-data')

  return (name, args, context) => {
    const call = parseCall(name, args)
    if (call === 'unknown-call' || call === 'bad-input') refuse(call)
    // The channels the user chose: the run's, when it names them, or the sample's own.
    const chosen = context?.slackChannels ?? channels?.map(channel => channel.id) ?? []
    const channel = channelOf(call)
    if (channel !== null && !chosen.includes(channel)) refuse('channel-not-chosen')
    switch (call.name) {
      case 'storage.get':
        return storage.get(call.key)
      case 'storage.set':
        if (!storage.set(call.key, call.value)) refuse('storage-full')
        return null
      case 'notify':
        context?.log(`Sample data: a notification, ${call.title}`)
        return null
      case 'sessions.list':
      case 'usage.get':
      case 'serviceStatus.get':
        return answer(calls, call.name)
      // A text job and a JSON job each want their own answer.
      case 'llm.job':
        return call.json ? { json: answer(job, 'json') } : { text: answer(job, 'text') }
      case 'discuss.request': {
        const now = Date.now()
        if (lastDiscuss !== null && now - lastDiscuss < discussWait) refuse('discuss-too-soon')
        lastDiscuss = now
        context?.log(`Sample data: a Discuss request, ${call.title}`)
        return null
      }
      // The chosen channels the sample lists, in the order they were chosen, as Bifrost gives the
      // chosen channels Slack still has.
      case 'slack.channels': {
        if (channels === null) refuse('no-sample-data')
        const named = (id: string) => channels.filter(channel => channel.id === id)
        return chosen.flatMap(named).map(({ id, name }) => ({ id, name }))
      }
      case 'slack.history':
        return fitted(messages(history, call.channel).slice(0, call.limit), false)
      case 'slack.thread':
        return fitted(messages(threads, threadKey(call.channel, call.ts)), true)
      case 'slack.user': {
        if (users === null) refuse('no-sample-data')
        return Object.hasOwn(users, call.id) ? { id: call.id, name: users[call.id] ?? '' } : null
      }
    }
  }
}

// The most bytes a Slack page's answer takes: the host's 64 KiB line, less a KiB for the rest of
// the result line (SlackPage.answerBytes).
export const answerBytes = 64 * 1024 - 1_024

const wire = (message: SlackMessage): Json => ({ ...message })

// The page as Bifrost gives it, cut to answerBytes (SlackPage.fitted), as 50 messages of 4,000
// units can be far over the host's line. A channel's page keeps the newest messages that fit. A
// thread's keeps its parent and then the newest replies that fit, oldest first as ever.
function fitted(messages: readonly SlackMessage[], thread: boolean): Json {
  const page = (kept: readonly SlackMessage[]): Json => ({
    fetchedAt: null,
    messages: kept.map(wire),
    pending: false,
  })
  let size = bytes(page([]))
  const kept: SlackMessage[] = []
  const fits = (message: SlackMessage) => {
    const more = bytes(wire(message)) + (kept.length === 0 ? 0 : 1)
    if (size + more > answerBytes) return false
    size += more
    kept.push(message)
    return true
  }
  const [parent, ...replies] = messages
  if (!thread || parent === undefined) {
    for (const message of messages) if (!fits(message)) break
    return page(kept)
  }
  if (!fits(parent)) return page([])
  for (const reply of replies.reverse()) if (!fits(reply)) break
  return page([parent, ...kept.slice(1).reverse()])
}

// The run's storage, measured as Bifrost measures the real one: each entry is its key and value as
// compact JSON with a colon between, and the values together are those entries inside braces with
// a comma between each, which can't go over storageBytes.
class SampleStorage {
  private readonly values = new Map<string, Json>()
  private readonly sizes = new Map<string, number>()
  private entryBytes = 0

  constructor(values: JsonObject) {
    for (const [key, value] of Object.entries(values)) {
      if (value !== null) this.put(key, value, entrySize(key, value))
    }
  }

  get(key: string): Json {
    return this.values.get(key) ?? null
  }

  // A null value removes the key. A value that would take the values past the cap changes
  // nothing, and gives false.
  set(key: string, value: Json): boolean {
    const old = this.sizes.get(key)
    if (value === null) {
      if (old !== undefined) {
        this.values.delete(key)
        this.sizes.delete(key)
        this.entryBytes -= old
      }
      return true
    }
    const size = entrySize(key, value)
    const count = this.values.size + (old === undefined ? 1 : 0)
    if (totalBytes(this.entryBytes - (old ?? 0) + size, count) > limits.storageBytes) return false
    this.entryBytes -= old ?? 0
    this.put(key, value, size)
    return true
  }

  private put(key: string, value: Json, size: number) {
    this.values.set(key, value)
    this.sizes.set(key, size)
    this.entryBytes += size
  }
}

const bytes = (value: Json) => Buffer.byteLength(JSON.stringify(value), 'utf8')

function entrySize(key: string, value: Json): number {
  return bytes(key) + 1 + bytes(value)
}

function totalBytes(entries: number, count: number): number {
  return 2 + entries + Math.max(0, count - 1)
}
