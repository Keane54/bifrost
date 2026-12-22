// Bifrost's checks of a call's name and args (the generated ModuleCall.parse), so the sample
// answers turn a call down where Bifrost would, and the batch checker takes a DiscussButton's
// cards exactly as a Discuss request does. A name Bifrost doesn't know is unknown-call, and args of
// any other shape, a key it doesn't know included, are bad-input.

import type { DiscussCard } from '../client/calls.ts'
import { limits } from '../client/generated/index.ts'
import { readDiscussCard } from './generated/discuss.ts'
import type { ParsedCall } from './generated/index.ts'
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
export { parseCall } from './generated/index.ts'
export type { ParsedCall }

// The shapes of Slack's ids, slack.json's formats (SlackIDs.swift). A channel is C and 8 to 12
// capital letters or digits, which leaves out direct messages (D) and group messages (G), a user
// is U or W and the same, and a message's ts is 10 digits, a dot and 6 digits.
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
// included, is null, so a DiscussButton's cards can't drift from a call's.
export function discussCards(value: unknown): DiscussCard[] | null {
  if (value === undefined) return []
  if (!Array.isArray(value) || value.length > limits.discussCards) return null
  const cards: DiscussCard[] = []
  for (const item of value) {
    const card = readDiscussCard(item)
    if (card === undefined) return null
    cards.push(card)
  }
  return cards
}

// A storage key holds 1 to storageKey of a-z, 0-9, ".", "_" and "-", as storage.json's key
// format says.
export function storageKey(value: unknown): string | null {
  return storageFormats.isKey(value) ? value : null
}
