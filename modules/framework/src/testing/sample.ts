// Answers a module's calls the way Bifrost does while Use sample data is on (SampleServices.swift),
// so a test can run a module against its own sample-data.json. Storage lives in memory, starting
// from the sample's values and keeping the real storage's cap, a notification and a Discuss request
// only go to the log, and the calls that read Bifrost's data get the sample's answer or are turned
// down with no-sample-data. Each call is read first as Bifrost reads it, so args it would turn down
// are turned down here too. runModule checks the module's permissions before a call gets here, as
// Bifrost does, and Bifrost also checks how fast it calls, which these answers don't.
import { Buffer } from 'node:buffer'

import type { PermissionId } from '../build/manifest.ts'
import { checkSampleData } from '../build/sample-data.ts'
import { BifrostCallError, limits } from '../client/calls.ts'
import type { Json } from '../client/calls.ts'
import { parseCall } from './call-args.ts'

// Somewhere for an answer to write a line to the run's log, as Bifrost writes one to its Event
// log.
export interface AnswerContext {
  log(text: string): void
}

// Bifrost's side of a module's calls in a test: the answer to one call, or a throw of {code,
// message}, such as a BifrostCallError, to turn it down with that code.
export type Answer = (name: string, args: Json, context?: AnswerContext) => Json | Promise<Json>

// The texts Bifrost turns a call down with (CallRefusal.message), for the codes these answers use.
export const refusalTexts = Object.freeze({
  'not-allowed': "This module doesn't have the permission this call needs.",
  'unknown-call': "Bifrost doesn't know this call.",
  'bad-input': "This call's args aren't in the shape it needs.",
  'storage-full': "This module's storage can't go over 1 MB.",
  'discuss-too-soon': 'Wait a moment before you ask again.',
  'no-sample-data': 'sample-data.json has no answer for this call.',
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

  // The call's answer from the sample, or no-sample-data when the sample has none, where a null
  // the sample gives, such as usage.get's, is an answer.
  const answer = (from: JsonObject, key: string): Json =>
    Object.hasOwn(from, key) ? (from[key] as Json) : refuse('no-sample-data')

  return (name, args, context) => {
    const call = parseCall(name, args)
    if (call === 'unknown-call' || call === 'bad-input') refuse(call)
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
    }
  }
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
