// Checks a module's sample-data.json the way Bifrost reads it for Use sample data (SampleData.parse
// in SampleData.swift), so the build and the sample answers refuse a file Bifrost would, in
// Bifrost's own words: version 1, only the keys it knows at the top and in calls, storage keys
// storage.set takes within the storage cap, the answers of the calls that read Bifrost's data, and
// a job's text and JSON answers. The data calls' rows and usage.get's answer are read with the
// check bifrost-data.json generates, so a row Bifrost would refuse fails here too.
// Slack's answers are checked here in full, and read the way Bifrost reads them, with names and
// text cleaned and cut, so the sample answers give a module what Bifrost would: up to 20 channels,
// each once, as {id, name}, each channel's messages keyed by its id, each thread's parent and
// replies keyed "C…/ts", and each user's name keyed by their id.
import { Buffer } from 'node:buffer'

import { limits } from '../client/calls.ts'
import type { SlackChannel, SlackMessage } from '../client/calls.ts'
import { slackIDs, storageKey } from '../testing/call-args.ts'
import { checkBifrostDataSample } from '../testing/generated/bifrost-data.ts'
import { isHidden } from '../text.ts'
import { byCodePoint, printableKey } from './manifest.ts'

export const sampleRules = Object.freeze({
  // The most the file can be (InstallLimits.sampleDataBytes).
  maxBytes: 1_048_576,
  // How deep its arrays and objects can nest (InstallLimits.nesting), the file itself included.
  nesting: 16,
  // The longest a key's path gets in a refusal, as in a manifest's.
  pathLength: 60,
  topKeys: ['version', 'storage', 'calls'],
  callKeys: [
    'sessions.list',
    'usage.get',
    'serviceStatus.get',
    'llm.job',
    'slack.channels',
    'slack.history',
    'slack.thread',
    'slack.user',
  ],
  // The most channels slack.channels can list, as no module can have more chosen
  // (ModuleRecord.mostChannels).
  mostChannels: 20,
  // Slack's cap on a channel's name, which a user's name is cut to as well
  // (SlackChannel.nameUnits), and the most of a message's text a module gets, "…" included
  // (SlackMessage.textUnits), both in UTF-16 units.
  nameUnits: 80,
  textUnits: 4_000,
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
  // Each data call's answer as Bifrost reads it, where only usage.get's can be null, which it
  // gives before Bifrost has read any usage.
  for (const name of ['sessions.list', 'usage.get', 'serviceStatus.get']) {
    if (Object.hasOwn(calls, name) && checkBifrostDataSample(name, calls[name]) === null) {
      throw new SampleDataError('badAnswer', name)
    }
  }
  if (Object.hasOwn(calls, 'llm.job') && !isJobAnswer(calls['llm.job'])) {
    throw new SampleDataError('badAnswer', 'llm.job')
  }
  const slack: [string, (value: unknown) => unknown][] = [
    ['slack.channels', sampleChannels],
    ['slack.history', sampleHistory],
    ['slack.thread', sampleThreads],
    ['slack.user', sampleUsers],
  ]
  for (const [name, read] of slack) {
    if (Object.hasOwn(calls, name) && read(calls[name]) === null) {
      throw new SampleDataError('badAnswer', name)
    }
  }
}

// slack.channels' answer as Bifrost reads it: at most mostChannels channels, each once, or null.
export function sampleChannels(value: unknown): SlackChannel[] | null {
  if (!Array.isArray(value) || value.length > sampleRules.mostChannels) return null
  const read = value.map(sampleChannel)
  if (!read.every(channel => channel !== null)) return null
  return new Set(read.map(channel => channel.id)).size === read.length ? read : null
}

// A channel as slack.channels gives it: exactly a public channel's id and a name, which is
// cleaned, on one line and cut as Slack's are, and can't then be empty (SlackChannel(wire:)).
function sampleChannel(value: unknown): SlackChannel | null {
  if (!hasExactly(value, ['id', 'name']) || !slackIDs.isChannel(value.id)) return null
  const name = typeof value.name === 'string' ? sampleName(value.name) : null
  return name === null ? null : { id: value.id, name }
}

// slack.history's answers, each channel's messages newest first under its id, or null.
export function sampleHistory(value: unknown): Record<string, SlackMessage[]> | null {
  return sampleMessages(value, slackIDs.isChannel)
}

// slack.thread's answers, each thread's parent and then its replies under threadKey, or null.
export function sampleThreads(value: unknown): Record<string, SlackMessage[]> | null {
  return sampleMessages(value, isThreadKey)
}

// A thread's key: its channel's id and its parent's ts with a slash between.
export function threadKey(channel: string, ts: string): string {
  return `${channel}/${ts}`
}

// An object whose every key isKey takes, each holding a list of messages in the shape slack.history
// and slack.thread give them, or null.
function sampleMessages(
  value: unknown,
  isKey: (key: string) => boolean,
): Record<string, SlackMessage[]> | null {
  if (!isObject(value) || !Object.keys(value).every(isKey)) return null
  const read: Record<string, SlackMessage[]> = {}
  for (const [key, list] of Object.entries(value)) {
    if (!Array.isArray(list)) return null
    const messages = list.map(sampleMessage)
    if (!messages.every(message => message !== null)) return null
    read[key] = messages
  }
  return read
}

const messageKeys = ['edited', 'replies', 'text', 'threadTs', 'ts', 'user']

// A message in the shape slack.history gives it, with exactly its six keys, ids of Slack's own
// form or null where they can be, and a whole count of replies, with its text cleaned and cut as
// Slack's is (SlackMessage(wire:)).
function sampleMessage(value: unknown): SlackMessage | null {
  if (!hasExactly(value, messageKeys)) return null
  const { ts, user, text, threadTs, replies, edited } = value
  if (!slackIDs.isTimestamp(ts) || typeof text !== 'string' || typeof edited !== 'boolean') {
    return null
  }
  if (!(user === null || slackIDs.isUser(user))) return null
  if (!(threadTs === null || slackIDs.isTimestamp(threadTs))) return null
  if (typeof replies !== 'number' || !Number.isInteger(replies)) return null
  if (replies < 0 || replies > 1_000_000) return null
  return { ts, user, text: messageText(text), threadTs, replies, edited }
}

function isThreadKey(key: string): boolean {
  const parts = key.split('/')
  return parts.length === 2 && slackIDs.isChannel(parts[0]) && slackIDs.isTimestamp(parts[1])
}

// slack.user's names, each keyed by a user's id and cleaned as a channel's name is, or null.
export function sampleUsers(value: unknown): Record<string, string> | null {
  if (!isObject(value)) return null
  const read: Record<string, string> = {}
  for (const [id, given] of Object.entries(value)) {
    const name = typeof given === 'string' ? sampleName(given) : null
    if (!slackIDs.isUser(id) || name === null) return null
    read[id] = name
  }
  return read
}

// True for an object with exactly these keys.
function hasExactly(value: unknown, keys: readonly string[]): value is Fields {
  if (!isObject(value)) return false
  const own = Object.keys(value)
  return own.length === keys.length && keys.every(key => Object.hasOwn(value, key))
}

// A name as Bifrost keeps it: cleaned onto one line, trimmed and cut to nameUnits, and null when
// that leaves nothing.
function sampleName(text: string): string | null {
  const name = cut(trimmed(bifrostClean(text, false)), sampleRules.nameUnits)
  return name === '' ? null : name
}

// A message's text as Bifrost keeps it: cleaned with its lines kept, and cut to textUnits with
// "…" at the end when it's longer (SlackMessage.clean).
function messageText(text: string): string {
  const clean = bifrostClean(text, true)
  if (clean.length <= sampleRules.textUnits) return clean
  return cut(clean, sampleRules.textUnits - 1) + '\u{2026}'
}

// The text as Bifrost's own cleanText leaves it (Rules.swift), with every hidden character taken
// out, LF and tab too unless lines keeps them. The renderer's cleanText turns those two into
// spaces instead, so it can't stand in for this one.
function bifrostClean(text: string, lines: boolean): string {
  let kept = ''
  for (const character of text) {
    const code = character.codePointAt(0) ?? 0
    if (!isHidden(code) || (lines && (code === 0x0a || code === 0x09))) kept += character
  }
  return kept
}

// Characters as Swift counts them, which Intl.Segmenter's graphemes stand in for.
const characters = new Intl.Segmenter(undefined, { granularity: 'grapheme' })
const startsWithSpace = /^\p{White_Space}/u

// The text without the characters at either end whose first scalar is white space, as Swift's
// trimmed() leaves it.
function trimmed(text: string): string {
  const parts = Array.from(characters.segment(text), part => part.segment)
  let start = 0
  let end = parts.length
  while (start < end && startsWithSpace.test(parts[start] ?? '')) start += 1
  while (end > start && startsWithSpace.test(parts[end - 1] ?? '')) end -= 1
  return parts.slice(start, end).join('')
}

// The longest run of whole characters from the start that fits in max UTF-16 units
// (FieldText.cut).
function cut(text: string, max: number): string {
  let kept = ''
  for (const { segment } of characters.segment(text)) {
    if (kept.length + segment.length > max) break
    kept += segment
  }
  return kept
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
