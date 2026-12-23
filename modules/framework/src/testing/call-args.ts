// Bifrost's checks of a call's name and args (the generated ModuleCall.parse), so the sample
// answers turn a call down where Bifrost would, and the batch checker takes a DiscussButton's
// cards exactly as a Discuss request does. A name Bifrost doesn't know is unknown-call, and args of
// any other shape, a key it doesn't know included, are bad-input.

import type { DiscussCard, Json } from '../client/calls.ts'
import type { ClientLimits } from '../client/generated/baseline.ts'
import { limits as ownLimits } from '../client/generated/index.ts'
import { readDiscussCard } from './generated/discuss.ts'
import type { ParsedCall } from './generated/index.ts'
import { parseCall } from './generated/index.ts'
import { slackFormats } from './generated/slack.ts'
import { storageFormats } from './generated/storage.ts'

// The text checks the generated parse calls, which live in a file of their own so the generated
// files never import this one, which imports them.
export { callText, hasStackedMarks, maxMarksPerCharacter } from './call-text.ts'
// A call as Bifrost reads it, and the reading itself, which the specs generate: every call is read
// by its capability's parse, which takes a null that's there as a value, so notify's null body and
// slack.history's null limit are bad-input as in Bifrost. A job's prompt and input are the one
// text that's cleaned rather than turned down, and the caps and the blank check read the cleaned
// text.
export type { ParsedCall }
export { parseCall }

// The call as the Bifrost with these limits reads it, which can be one with lower limits than this
// SDK's own. The generated reading has this SDK's written into it, so the ones given are held to
// what it read, and a slack.history that leaves limit out asks for that Bifrost's own number. A
// limit above this SDK's makes no difference here, as the reading has turned the call down by then.
export function readCall(
  name: string,
  args: Json,
  limits: ClientLimits,
): ParsedCall | 'unknown-call' | 'bad-input' {
  const call = parseCall(name, args)
  if (typeof call === 'string') return call
  if (call.name === 'slack.history' && !Object.hasOwn(args as object, 'limit')) {
    return { ...call, limit: limits.slackHistoryDefault }
  }
  return isWithin(call, limits) ? call : 'bad-input'
}

// Whether every arg is within the limits. Each call is named, so one that's added can't go
// unnoticed, and older-host.test.ts holds this to every limit of a call the specs have.
function isWithin(call: ParsedCall, limits: ClientLimits): boolean {
  switch (call.name) {
    case 'storage.get':
    case 'storage.set':
      return call.key.length <= limits.storageKey
    case 'notify':
      return call.title.length <= limits.notifyTitle && call.body.length <= limits.notifyBody
    case 'llm.job':
      return call.prompt.length <= limits.jobPrompt && call.input.length <= limits.jobInput
    case 'discuss.request':
      return call.title.length <= limits.discussTitle && areCardsWithin(call.cards, limits)
    case 'slack.history':
      return call.limit <= limits.slackHistory
    case 'sessions.list':
    case 'usage.get':
    case 'serviceStatus.get':
    case 'slack.channels':
    case 'slack.thread':
    case 'slack.user':
      return true
  }
}

function areCardsWithin(cards: readonly DiscussCard[], limits: ClientLimits): boolean {
  const fits = ({ label, text }: DiscussCard) =>
    label.length <= limits.discussLabel && text.length <= limits.discussText
  return cards.length <= limits.discussCards && cards.every(fits)
}

// The shapes of Slack's ids, slack.json's formats (SlackIDs.swift). A channel is a capital letter
// and 8 to 30 more or digits, a user is U or W and the same, and a message's ts is 10 digits, a dot
// and 6 digits. A shape doesn't say a module may read the channel: only the user's choice does.
export const slackIDs = Object.freeze({
  isChannel: slackFormats.isChannel,
  isUser: slackFormats.isUser,
  isTimestamp: slackFormats.isTs,
})

// The channel a Slack call reads, which Bifrost checks the user chose for the module before
// anything answers it, or null for a call that names none.
export function channelOf(call: ParsedCall): string | null {
  return call.name === 'slack.history' || call.name === 'slack.thread' ? call.channel : null
}

// A Discuss request's cards, as the call takes them (DiscussRequest.cards): none when they're left
// out, and otherwise up to discussCards cards, each read by discuss.json's generated card check
// as Swift's DiscussCard(wire:limits:) reads it, so each holds exactly a label on one line and a
// text where LF and tab can go, neither empty and each within its cap. Anything else, null
// included, is null, so a DiscussButton's cards can't drift from a call's. The limits are this
// SDK's own unless a run plays a Bifrost with others.
export function discussCards(
  value: unknown,
  limits: ClientLimits = ownLimits,
): DiscussCard[] | null {
  if (value === undefined) return []
  if (!Array.isArray(value) || value.length > limits.discussCards) return null
  const cards: DiscussCard[] = []
  for (const item of value) {
    const card = readDiscussCard(item)
    if (card === undefined) return null
    cards.push(card)
  }
  return areCardsWithin(cards, limits) ? cards : null
}

// A storage key holds 1 to storageKey of a-z, 0-9, ".", "_" and "-", as storage.json's key
// format says.
export function storageKey(value: unknown): string | null {
  return storageFormats.isKey(value) ? value : null
}
