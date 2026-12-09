// Checks a module's sample-data.json the way Bifrost reads it for Use sample data (SampleData.parse
// in SampleData.swift), so the build and the sample answers refuse a file Bifrost would, in
// Bifrost's own words: version 1, only the keys it knows at the top and in calls, storage keys
// storage.set takes within the storage cap, a list for sessions.list and serviceStatus.get, and a
// job's text and JSON answers. The rows in those lists and usage.get's answer are read by
// Bifrost's own session, usage and service types, so their shapes are left for Bifrost to check.
import { Buffer } from 'node:buffer'

import { limits } from '../client/calls.ts'
import { storageKey } from '../testing/call-args.ts'
import { byCodePoint, printableKey } from './manifest.ts'

export const sampleRules = Object.freeze({
  // The most the file can be (InstallLimits.sampleDataBytes).
  maxBytes: 1_048_576,
  // How deep its arrays and objects can nest (InstallLimits.nesting), the file itself included.
  nesting: 16,
  // The longest a key's path gets in a refusal, as in a manifest's.
  pathLength: 60,
  topKeys: ['version', 'storage', 'calls'],
  callKeys: ['sessions.list', 'usage.get', 'serviceStatus.get', 'llm.job'],
})

// Bifrost's refusal texts (SampleRefusal.text), with {key} where it puts the key.
export const sampleRefusals = Object.freeze({
  notJSON: "sample-data.json isn't valid JSON.",
  unknownKey: "sample-data.json has a key Bifrost doesn't know: {key}",
  badAnswer: "sample-data.json has an answer that isn't the shape the real call gives: {key}",
})

export type SampleRefusal = keyof typeof sampleRefusals

export class SampleDataError extends Error {
  readonly refusal: SampleRefusal

  constructor(refusal: SampleRefusal, key = '') {
    super(sampleRefusals[refusal].replace('{key}', () => key))
    this.name = 'SampleDataError'
    this.refusal = refusal
  }
}

type Fields = Record<string, unknown>

const isObject = (value: unknown): value is Fields =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

// The key's path as a refusal names it, with only the author's key made printable.
const shown = (path: string, key: string) =>
  (path + printableKey(key, sampleRules.pathLength)).slice(0, sampleRules.pathLength)

// The first key in Swift's sorted order that isn't known, so the refusal doesn't change from one
// read to the next.
function refuseUnknownKey(fields: Fields, known: readonly string[], path: string) {
  const first = Object.keys(fields)
    .filter(key => !known.includes(key))
    .sort(byCodePoint)[0]
  if (first !== undefined) throw new SampleDataError('unknownKey', shown(path, first))
}

// Throws a SampleDataError with Bifrost's text when it wouldn't take the file, which is the value
// JSON.parse gives. The version goes first, so a file for a later Bifrost hears that rather than
// something about a key it doesn't know yet.
export function checkSampleData(value: unknown): void {
  if (!isObject(value)) throw new SampleDataError('notJSON')
  if (!Object.hasOwn(value, 'version') || value.version !== 1) {
    throw new SampleDataError('badAnswer', 'version')
  }
  refuseUnknownKey(value, sampleRules.topKeys, '')
  let calls: Fields = {}
  if (Object.hasOwn(value, 'calls')) {
    if (!isObject(value.calls)) throw new SampleDataError('badAnswer', 'calls')
    refuseUnknownKey(value.calls, sampleRules.callKeys, 'calls.')
    calls = value.calls
  }
  if (Object.hasOwn(value, 'storage')) checkStorage(value.storage)
  // Only usage.get can answer null, which it gives before Bifrost has read any usage.
  for (const name of ['sessions.list', 'serviceStatus.get']) {
    if (Object.hasOwn(calls, name) && !Array.isArray(calls[name])) {
      throw new SampleDataError('badAnswer', name)
    }
  }
  if (Object.hasOwn(calls, 'llm.job') && !isJobAnswer(calls['llm.job'])) {
    throw new SampleDataError('badAnswer', 'llm.job')
  }
}

// Storage holds keys storage.set takes, and values that fit the storage cap as compact JSON once
// the nulls, which storage.set would remove, are gone. The file's own cap is the same size, so
// only a sample given to the test harness as a value can go over it.
function checkStorage(value: unknown) {
  if (!isObject(value)) throw new SampleDataError('badAnswer', 'storage')
  const bad = Object.keys(value)
    .filter(key => storageKey(key) === null)
    .sort(byCodePoint)[0]
  if (bad !== undefined) throw new SampleDataError('badAnswer', shown('storage.', bad))
  const kept = Object.fromEntries(Object.entries(value).filter(([, each]) => each !== null))
  if (Buffer.byteLength(JSON.stringify(kept), 'utf8') > limits.storageBytes) {
    throw new SampleDataError('badAnswer', 'storage')
  }
}

// A job's answers, {"text": ...} for a text job and {"json": ...} for a JSON one, at least one of
// them, where the text is a string and the JSON can be anything, null included.
function isJobAnswer(value: unknown): boolean {
  if (!isObject(value)) return false
  const keys = Object.keys(value)
  if (keys.length === 0 || !keys.every(key => key === 'text' || key === 'json')) return false
  return !Object.hasOwn(value, 'text') || typeof value.text === 'string'
}
