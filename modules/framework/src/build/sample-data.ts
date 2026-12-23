// Checks a module's sample-data.json the way Bifrost reads it for Use sample data (SampleData.parse
// in SampleData.swift), so the build and the sample answers refuse a file Bifrost would, in
// Bifrost's own words: version 1, only the keys it knows at the top and in calls, storage keys
// storage.set takes within the storage cap, the answers of the calls that read Bifrost's data, a
// job's text and JSON answers, and Slack's. The data calls' and Slack's answers are read with the
// checks bifrost-data.json and slack.json generate, so an answer Bifrost would refuse fails here
// too: up to 20 channels, each once, as {id, name}, each channel's messages keyed by its id, each
// thread's parent and replies keyed "C…/ts", and each user's name keyed by their id, with names
// and text cleaned and cut as Bifrost's are. It's stricter than Bifrost in one way: Bifrost leaves
// out a call or a key of an answer it doesn't know, as a later Bifrost may have it, where a build
// only knows its own framework's, so one it doesn't know is a typo to it.
import { Buffer } from 'node:buffer'
import { existsSync } from 'node:fs'
import { resolve } from 'node:path'

import { limits } from '../client/generated/index.ts'
import { storageKey } from '../testing/call-args.ts'
import { listed } from '../testing/check-answer.ts'
import { checkBifrostDataSample } from '../testing/generated/bifrost-data.ts'
import { sampleCallKeys, sampleShapes, sampleTopKeys } from '../testing/generated/index.ts'
import { checkSlackSample } from '../testing/generated/slack.ts'
import { buildDefaults, readModuleFile } from './files.ts'
import { byCodePoint, parseModuleJSON, printableKey } from './manifest.ts'
import type { Place } from './sample-place.ts'
import { isObject, keyed, placeIn } from './sample-place.ts'
import { sampleSays } from './sample-shape.ts'

export const sampleRules = Object.freeze({
  // The most the file can be (InstallLimits.sampleDataBytes).
  maxBytes: 1_048_576,
  // How deep its arrays and objects can nest (InstallLimits.nesting), the file itself included.
  nesting: 16,
  // The longest a key's path gets in a refusal, as in a manifest's.
  pathLength: 60,
  // The keys it takes at the top and in calls, from the specs (SampleData.topKeys and callKeys).
  topKeys: sampleTopKeys,
  callKeys: sampleCallKeys,
})

// Bifrost's refusal texts (SampleRefusal.text), with {key} where it puts the key.
export const sampleRefusals = Object.freeze({
  notJSON: "sample-data.json isn't valid JSON.",
  unknownKey: "sample-data.json has a key Bifrost doesn't know: {key}",
  badAnswer: "sample-data.json has an answer that isn't the shape the real call gives: {key}",
})

export type SampleRefusal = keyof typeof sampleRefusals

/** Sample data Bifrost would refuse, with Bifrost's own words as its message. */
export class SampleDataError extends Error {
  /** Which rule it broke. */
  readonly refusal: SampleRefusal
  /** Where in the file it's wrong and what goes there, when it's in one place. */
  readonly place: { readonly path: string; readonly expected: string } | undefined
  /**
   * What goes at that place, then what the call or the storage does take, with an example, when
   * that's what is wrong.
   */
  readonly remedies: readonly string[]

  // about is the call or top-level key whose answer is wrong.
  constructor(refusal: SampleRefusal, key = '', about = '', place?: Place) {
    super(sampleRefusals[refusal].replace('{key}', () => key))
    this.name = 'SampleDataError'
    this.refusal = refusal
    const shape = Object.hasOwn(sampleShapes, about) ? sampleShapes[about] : undefined
    this.place = place
    this.remedies = [
      ...(place === undefined ? [] : [expectedAt(place)]),
      ...(shape === undefined ? [] : [sampleSays(shape)]),
    ]
  }
}

const expectedAt = ({ path, expected }: Place) =>
  `Expected ${expected} at ${path === '' ? 'the top level' : path}.`

type Fields = Readonly<Record<string, unknown>>

const anObject = 'an object'

// The key's path as a refusal names it, with only the author's key made printable.
const shown = (path: string, key: string) =>
  (path + printableKey(key, sampleRules.pathLength)).slice(0, sampleRules.pathLength)

// The first key in Swift's sorted order that isn't known, so the refusal doesn't change from one
// read to the next.
function refuseUnknownKey(fields: Fields, known: readonly string[], inside: string) {
  const first = Object.keys(fields)
    .filter(key => !known.includes(key))
    .sort(byCodePoint)[0]
  if (first === undefined) return
  const key = shown(inside === '' ? '' : `${inside}.`, first)
  const expected = `only the keys ${listed(known)}`
  throw new SampleDataError('unknownKey', key, '', { path: inside, expected })
}

/**
 * Reads a module's `sample-data.json` from its folder, as the file's bytes, or `null` when it has
 * none. It throws a `SampleDataError` for one Bifrost would refuse.
 */
// A module with none is fine for
// sample-data.json, but a file named here has to be there.
export function readSampleData(root: string, name?: string): Buffer | null {
  const file = name ?? buildDefaults.sampleData
  if (name === undefined && !existsSync(resolve(root, file))) return null
  const bytes = readModuleFile(root, file)
  // One over the cap, or nested deeper than Bifrost reads, isn't valid JSON to it.
  const parsed =
    bytes.length > sampleRules.maxBytes ? null : parseModuleJSON(bytes, sampleRules.nesting)
  if (parsed === null) throw new SampleDataError('notJSON')
  checkSampleData(parsed.value)
  return bytes
}

/** Checks sample data you've already parsed, and throws a `SampleDataError` if it's wrong. */
// The version goes first, so a file for a later Bifrost hears that rather than
// something about a key it doesn't know yet.
export function checkSampleData(value: unknown): void {
  if (!isObject(value)) throw new SampleDataError('notJSON')
  if (!Object.hasOwn(value, 'version') || value.version !== 1) {
    throw new SampleDataError('badAnswer', 'version', '', {
      path: 'version',
      expected: 'the number 1',
    })
  }
  refuseUnknownKey(value, sampleRules.topKeys, '')
  let calls: Fields = {}
  if (Object.hasOwn(value, 'calls')) {
    if (!isObject(value.calls)) {
      const place = { path: 'calls', expected: anObject }
      throw new SampleDataError('badAnswer', 'calls', '', place)
    }
    refuseUnknownKey(value.calls, sampleRules.callKeys, 'calls')
    calls = value.calls
  }
  if (Object.hasOwn(value, 'storage')) checkStorage(value.storage)
  for (const name of sampleCallKeys) {
    if (Object.hasOwn(calls, name)) answerChecks[name](calls, name)
  }
}

type AnswerCheck = (calls: Fields, name: string) => void

// Checks a call's answer as Bifrost reads it, with the reader its capability's spec generates.
const readBy =
  (check: typeof checkSlackSample): AnswerCheck =>
  (calls, name) =>
    checkAnswer(calls, name, check)

// How each call's answer is checked. It has every key the file's calls can hold, so a new call
// doesn't compile until it says how here, rather than letting any answer through. Only usage.get's
// can be null, which it gives before Bifrost has read any usage.
const answerChecks: Readonly<Record<(typeof sampleCallKeys)[number], AnswerCheck>> = {
  'sessions.list': readBy(checkBifrostDataSample),
  'usage.get': readBy(checkBifrostDataSample),
  'serviceStatus.get': readBy(checkBifrostDataSample),
  'llm.job': (calls, name) => checkJobAnswer(calls[name]),
  'slack.channels': readBy(checkSlackSample),
  'slack.history': readBy(checkSlackSample),
  'slack.thread': readBy(checkSlackSample),
  'slack.user': readBy(checkSlackSample),
}

// Refuses an answer of the wrong shape by its call, with the first key that's at fault when it's a
// key the answer hasn't got or one it's missing, as "pins in sessions.list". That's how Bifrost
// names a key it leaves out too.
function checkAnswer(calls: Fields, name: string, check: typeof checkSlackSample) {
  const faults: string[] = []
  if (check(name, calls[name], undefined, field => faults.push(field)) !== null) return
  const [field] = faults
  const { [name]: shape } = sampleShapes
  const place =
    shape === undefined
      ? undefined
      : placeIn(calls[name], shape, each => check(name, each) !== null, longestKey)
  if (field === undefined) throw new SampleDataError('badAnswer', name, name, place)
  const at = ` in ${name}`
  const key = printableKey(field, sampleRules.pathLength - at.length)
  throw new SampleDataError('badAnswer', key + at, name, place)
}

const longestKey = sampleRules.pathLength

// Storage holds keys storage.set takes, and values that fit the storage cap as compact JSON once
// the nulls, which storage.set would remove, are gone. The file's own cap is the same size, so
// only a sample given to the test harness as a value can go over it.
function checkStorage(value: unknown) {
  if (!isObject(value)) {
    const place = { path: 'storage', expected: anObject }
    throw new SampleDataError('badAnswer', 'storage', 'storage', place)
  }
  const bad = Object.keys(value)
    .filter(key => storageKey(key) === null)
    .sort(byCodePoint)[0]
  if (bad !== undefined) {
    const expected = `a key storage.set takes (1 to ${limits.storageKey} of a-z, 0-9, ., _ and -)`
    const place = { path: `storage${keyed(bad, longestKey)}`, expected }
    throw new SampleDataError('badAnswer', shown('storage.', bad), '', place)
  }
  const kept = Object.fromEntries(Object.entries(value).filter(([, each]) => each !== null))
  if (Buffer.byteLength(JSON.stringify(kept), 'utf8') > limits.storageBytes) {
    const expected = `values that come to ${limits.storageBytes} bytes or less`
    throw new SampleDataError('badAnswer', 'storage', '', { path: 'storage', expected })
  }
}

// A job's answers, {"text": ...} for a text job and {"json": ...} for a JSON one, at least one of
// them, where the text is a string and the JSON can be anything, null included.
function checkJobAnswer(value: unknown) {
  const refuse = (expected: string, field = '') => {
    const place = { path: `calls["llm.job"]${field}`, expected }
    throw new SampleDataError('badAnswer', 'llm.job', 'llm.job', place)
  }
  const keys = isObject(value) ? Object.keys(value) : []
  if (keys.length === 0 || !keys.every(key => key === 'text' || key === 'json')) {
    refuse('an object with text, json or both')
  }
  if (isObject(value) && Object.hasOwn(value, 'text') && typeof value.text !== 'string') {
    refuse('a string', '.text')
  }
}
