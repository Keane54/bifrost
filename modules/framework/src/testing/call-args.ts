// Bifrost's checks of a call's name and args (ModuleCall.parse in ModuleCall.swift), so the sample
// answers turn a call down where Bifrost would, and the batch checker takes a DiscussButton's
// cards exactly as a Discuss request does. A name Bifrost doesn't know is unknown-call, and args of
// any other shape, a key it doesn't know included, are bad-input.
import { limits } from '../client/calls.ts'
import type { DiscussCard, Json } from '../client/calls.ts'
import { cleanText, isHidden } from '../text.ts'

const LF = 0x0a
const TAB = 0x09

// A call as Bifrost reads it, with a job's text already cleaned.
export type ParsedCall =
  | { readonly name: 'storage.get'; readonly key: string }
  | { readonly name: 'storage.set'; readonly key: string; readonly value: Json }
  | { readonly name: 'notify'; readonly title: string; readonly body: string }
  | { readonly name: 'sessions.list' | 'usage.get' | 'serviceStatus.get' }
  | {
      readonly name: 'llm.job'
      readonly prompt: string
      readonly input: string
      readonly json: boolean
    }
  | { readonly name: 'discuss.request'; readonly title: string; readonly cards: DiscussCard[] }
  | { readonly name: 'slack.channels' }
  | { readonly name: 'slack.history'; readonly channel: string; readonly limit: number }
  | { readonly name: 'slack.thread'; readonly channel: string; readonly ts: string }
  | { readonly name: 'slack.user'; readonly id: string }

// The shapes of Slack's ids (SlackIDs.swift). A channel is C and 8 to 12 capital letters or
// digits, which leaves out direct messages (D) and group messages (G), a user is U or W and the
// same, and a message's ts is 10 digits, a dot and 6 digits.
export const slackIDs = Object.freeze({
  isChannel: (id: unknown): id is string =>
    typeof id === 'string' && /^C[A-Z0-9]{8,12}$/.test(id),
  isUser: (id: unknown): id is string => typeof id === 'string' && /^[UW][A-Z0-9]{8,12}$/.test(id),
  isTimestamp: (ts: unknown): ts is string =>
    typeof ts === 'string' && /^[0-9]{10}\.[0-9]{6}$/.test(ts),
})

// The channel a Slack call reads, which Bifrost checks the user chose for the module before
// anything answers it, or null for a call that names none.
export function channelOf(call: ParsedCall): string | null {
  return call.name === 'slack.history' || call.name === 'slack.thread' ? call.channel : null
}

export function parseCall(name: string, args: Json): ParsedCall | 'unknown-call' | 'bad-input' {
  switch (name) {
    case 'storage.get': {
      const fields = objectFields(args, ['key'])
      const key = storageKey(fields?.key)
      return key === null ? 'bad-input' : { name, key }
    }
    case 'storage.set': {
      const fields = objectFields(args, ['key', 'value'])
      const key = storageKey(fields?.key)
      const value = fields?.value
      return key === null || value === undefined ? 'bad-input' : { name, key, value }
    }
    case 'notify': {
      const fields = objectFields(args, ['title', 'body'])
      const title = callText(fields?.title, 1, limits.notifyTitle)
      const body = callText(fields?.body ?? '', 0, limits.notifyBody, [LF])
      return title === null || body === null ? 'bad-input' : { name, title, body }
    }
    case 'sessions.list':
    case 'usage.get':
    case 'serviceStatus.get':
      return objectFields(args, []) === null ? 'bad-input' : { name }
    case 'llm.job':
      return jobRequest(objectFields(args, ['prompt', 'input', 'json'])) ?? 'bad-input'
    case 'discuss.request': {
      const fields = objectFields(args, ['title', 'cards'])
      const title = callText(fields?.title, 1, limits.discussTitle)
      const cards = fields === null ? null : discussCards(fields.cards)
      return title === null || cards === null ? 'bad-input' : { name, title, cards }
    }
    case 'slack.channels':
      return objectFields(args, []) === null ? 'bad-input' : { name }
    // limit is a whole number from 1 to slackHistory, and slackHistoryDefault when it's left out.
    // A null limit isn't left out, so it's bad-input, as in Bifrost.
    case 'slack.history': {
      const fields = objectFields(args, ['channel', 'limit'])
      if (fields === null) return 'bad-input'
      const channel = fields.channel
      const limit = Object.hasOwn(fields, 'limit') ? fields.limit : limits.slackHistoryDefault
      if (!slackIDs.isChannel(channel) || typeof limit !== 'number') return 'bad-input'
      if (!Number.isInteger(limit) || limit < 1 || limit > limits.slackHistory) return 'bad-input'
      return { name, channel, limit }
    }
    case 'slack.thread': {
      const fields = objectFields(args, ['channel', 'ts'])
      const channel = fields?.channel
      const ts = fields?.ts
      if (!slackIDs.isChannel(channel) || !slackIDs.isTimestamp(ts)) return 'bad-input'
      return { name, channel, ts }
    }
    case 'slack.user': {
      const id = objectFields(args, ['id'])?.id
      return slackIDs.isUser(id) ? { name, id } : 'bad-input'
    }
    default:
      return 'unknown-call'
  }
}

// A Discuss request's cards: none when they're left out, and otherwise up to discussCards objects
// that each hold exactly a label on one line and a text where LF and tab can go, neither empty and
// each within its cap. Anything else, null included, is null (DiscussRequest.cards).
export function discussCards(value: unknown): DiscussCard[] | null {
  if (value === undefined) return []
  if (!Array.isArray(value) || value.length > limits.discussCards) return null
  const cards: DiscussCard[] = []
  for (const item of value) {
    const fields = objectFields(item, ['label', 'text'])
    const label = callText(fields?.label, 1, limits.discussLabel)
    const text = callText(fields?.text, 1, limits.discussText, [LF, TAB])
    if (label === null || text === null) return null
    cards.push({ label, text })
  }
  return cards
}

// The most combining marks (Mn and Me) one character can carry in a text a module gives Bifrost to
// show (maxMarksPerCharacter).
export const maxMarksPerCharacter = 4

const marks = /[\p{Mn}\p{Me}]/gu
const characters = new Intl.Segmenter(undefined, { granularity: 'grapheme' })

// True when a character of the text carries more marks than maxMarksPerCharacter, where a
// character is what Intl.Segmenter takes as one, as Swift's Character is.
export function hasStackedMarks(text: string): boolean {
  for (const { segment } of characters.segment(text)) {
    if ((segment.match(marks)?.length ?? 0) > maxMarksPerCharacter) return true
  }
  return false
}

// The string when it holds min to max UTF-16 units, no hidden character apart from the allowed
// ones and no character piled with marks, and null otherwise (callText). Text outside a job is
// turned down rather than cleaned, so what Bifrost shows is exactly what the module sent.
export function callText(
  value: unknown,
  min: number,
  max: number,
  allowed: readonly number[] = [],
): string | null {
  if (typeof value !== 'string' || value.length < min || value.length > max) return null
  for (const character of value) {
    const code = character.codePointAt(0) ?? 0
    if (isHidden(code) && !allowed.includes(code)) return null
  }
  return hasStackedMarks(value) ? null : value
}

// The object's fields when every key is one of these, and null for anything else, so a misspelt
// optional key is turned down rather than quietly doing nothing.
function objectFields(value: unknown, keys: readonly string[]): Record<string, Json> | null {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return null
  return Object.keys(value).every(key => keys.includes(key))
    ? (value as Record<string, Json>)
    : null
}

// A storage key holds 1 to storageKey of a-z, 0-9, ".", "_" and "-".
export function storageKey(value: unknown): string | null {
  if (typeof value !== 'string' || value.length < 1 || value.length > limits.storageKey) return null
  return /^[a-z0-9._-]+$/.test(value) ? value : null
}

// A job's prompt and input are the one text that's cleaned rather than turned down, and the caps
// and the blank check read the cleaned text. A prompt is blank when it holds nothing but white
// space and characters that show nothing.
function jobRequest(fields: Record<string, Json> | null): ParsedCall | null {
  if (fields === null || typeof fields.prompt !== 'string') return null
  const prompt = cleanText(fields.prompt, true)
  if (isBlank(prompt) || prompt.length > limits.jobPrompt) return null
  if (fields.input !== undefined && typeof fields.input !== 'string') return null
  const input = cleanText(fields.input ?? '', true)
  if (input.length > limits.jobInput) return null
  if (fields.json !== undefined && typeof fields.json !== 'boolean') return null
  return { name: 'llm.job', prompt, input, json: fields.json ?? false }
}

const blank = /^[\p{White_Space}\p{Default_Ignorable_Code_Point}]*$/u

function isBlank(text: string): boolean {
  return blank.test(text)
}
