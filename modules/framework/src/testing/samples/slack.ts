// Sample mode's answers to slack.json's calls (SlackSamples.swift), from the sample's answers as
// slack.json's generated check reads them, with names and text cleaned and cut as Bifrost's are.
// The channels the sample's slack.channels lists are the ones the module counts as having chosen,
// unless the run names others, a channel's page is its newest limit messages and a thread's is its
// parent and replies under threadKey, and a page was never read from Slack, so its fetchedAt is
// null and it's never pending. Each page is cut to fit the host's line, as Bifrost cuts a real
// one. A user the sample doesn't name is null, as one Slack doesn't know is.
import { Buffer } from 'node:buffer'

import type { Json, SlackChannel, SlackMessage, SlackPage, SlackUser } from '../../client/calls.ts'
import type { SlackParsedCall } from '../generated/slack.ts'
import { checkSlackSample } from '../generated/slack.ts'

// The most bytes a Slack page's answer takes: the host's 64 KiB line, less a KiB for the rest of
// the result line (SlackPage.answerBytes).
export const answerBytes = 64 * 1024 - 1_024

// A thread's key: its channel's id and its parent's ts with a slash between.
export function threadKey(channel: string, ts: string): string {
  return `${channel}/${ts}`
}

// Whether a module may read the conversation, as Bifrost says for a real run and for its own sample
// mode (SlackEligibility.mayRead). A direct or a group message's id has the wire's form too, but no
// user could have chosen one. Whoever lets modules read more has to change both.
export const mayRead = (channel: string): boolean => channel.startsWith('C')

// The answers of one run: the channels the sample lists, as ids, and the answer to a call for the
// channels the user chose, or undefined when the sample has none for it, which the caller turns
// down with no-sample-data. The answer is as the revision of Slack given has it, or the newest with
// none, which the generated check sees to for everything the file holds. The page round a channel's
// messages and a user's {id, name} are made here instead, as the file holds neither, so each has to
// give every field its type has: a later one too, which the compiler asks for by name the day the
// spec gains it, and which then has to be left out for a revision before it.
export function slackSampleAnswers(calls: { readonly [key: string]: unknown }): {
  readonly channels: readonly string[] | null
  answer(call: SlackParsedCall, chosen: readonly string[], revision?: number): Json | undefined
} {
  // The sample's answer to the call as Bifrost reads it, or null when it has none.
  const read = <T>(key: string, revision?: number): T | null =>
    Object.hasOwn(calls, key)
      ? ((checkSlackSample(key, calls[key], revision)?.value as T | undefined) ?? null)
      : null
  const messages = (from: Record<string, SlackMessage[]> | null, key: string) =>
    from !== null && Object.hasOwn(from, key) ? from[key] : undefined

  return {
    channels: read<SlackChannel[]>('slack.channels')?.map(channel => channel.id) ?? null,
    answer(call, chosen, revision) {
      switch (call.name) {
        // The chosen channels the sample lists, in the order they were chosen, as Bifrost gives
        // the chosen channels Slack still has.
        case 'slack.channels': {
          const channels = read<SlackChannel[]>(call.name, revision)
          if (channels === null) return undefined
          const named = (id: string) => channels.filter(channel => channel.id === id)
          return chosen.flatMap(named).map(channel => ({ ...channel }))
        }
        case 'slack.history': {
          const page = messages(read(call.name, revision), call.channel)
          return page === undefined ? undefined : fitted(page.slice(0, call.limit), false)
        }
        case 'slack.thread': {
          const page = messages(read(call.name, revision), threadKey(call.channel, call.ts))
          return page === undefined ? undefined : fitted(page, true)
        }
        case 'slack.user': {
          const users = read<Record<string, string>>(call.name, revision)
          if (users === null) return undefined
          if (!Object.hasOwn(users, call.id)) return null
          return { id: call.id, name: users[call.id] ?? '' } satisfies Every<SlackUser>
        }
      }
    },
  }
}

// Every field of an answer, one the client's type makes optional included.
type Every<T> = Record<keyof T, Json>

const wire = (message: SlackMessage): Json => ({ ...message })

// The page as Bifrost gives it, cut to answerBytes (SlackPage.fitted), as 50 messages of 4,000
// units can be far over the host's line. A channel's page keeps the newest messages that fit. A
// thread's keeps its parent and then the newest replies that fit, oldest first as ever.
function fitted(messages: readonly SlackMessage[], thread: boolean): Json {
  const page = (kept: readonly SlackMessage[]): Json =>
    ({
      fetchedAt: null,
      messages: kept.map(wire),
      pending: false,
    }) satisfies Every<SlackPage>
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

const bytes = (value: Json) => Buffer.byteLength(JSON.stringify(value), 'utf8')
