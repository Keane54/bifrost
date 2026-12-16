// Sample mode's answers to slack.json's calls (SlackSamples.swift), from the sample's answers as
// slack.json's generated check reads them, with names and text cleaned and cut as Bifrost's are.
// The channels the sample's slack.channels lists are the ones the module counts as having chosen,
// unless the run names others, a channel's page is its newest limit messages and a thread's is its
// parent and replies under threadKey, and a page was never read from Slack, so its fetchedAt is
// null and it's never pending. Each page is cut to fit the host's line, as Bifrost cuts a real
// one. A user the sample doesn't name is null, as one Slack doesn't know is.
import { Buffer } from 'node:buffer'

import type { Json, SlackChannel, SlackMessage } from '../../client/calls.ts'
import { checkSlackSample } from '../generated/slack.ts'
import type { SlackParsedCall } from '../generated/slack.ts'

// The most bytes a Slack page's answer takes: the host's 64 KiB line, less a KiB for the rest of
// the result line (SlackPage.answerBytes).
export const answerBytes = 64 * 1024 - 1_024

// A thread's key: its channel's id and its parent's ts with a slash between.
export function threadKey(channel: string, ts: string): string {
  return `${channel}/${ts}`
}

// The answers of one run: the channels the sample lists, as ids, and the answer to a call for the
// channels the user chose, or undefined when the sample has none for it, which the caller turns
// down with no-sample-data.
export function slackSampleAnswers(calls: { readonly [key: string]: unknown }): {
  readonly channels: readonly string[] | null
  answer(call: SlackParsedCall, chosen: readonly string[]): Json | undefined
} {
  // The sample's answer to the call as Bifrost reads it, or null when it has none.
  const read = <T>(key: string): T | null =>
    Object.hasOwn(calls, key) ? ((checkSlackSample(key, calls[key])?.value as T) ?? null) : null
  const channels = read<SlackChannel[]>('slack.channels')
  const history = read<Record<string, SlackMessage[]>>('slack.history')
  const threads = read<Record<string, SlackMessage[]>>('slack.thread')
  const users = read<Record<string, string>>('slack.user')
  const messages = (from: Record<string, SlackMessage[]> | null, key: string) =>
    from !== null && Object.hasOwn(from, key) ? from[key] : undefined

  return {
    channels: channels?.map(channel => channel.id) ?? null,
    answer(call, chosen) {
      switch (call.name) {
        // The chosen channels the sample lists, in the order they were chosen, as Bifrost gives
        // the chosen channels Slack still has.
        case 'slack.channels': {
          if (channels === null) return undefined
          const named = (id: string) => channels.filter(channel => channel.id === id)
          return chosen.flatMap(named).map(({ id, name }) => ({ id, name }))
        }
        case 'slack.history': {
          const page = messages(history, call.channel)
          return page === undefined ? undefined : fitted(page.slice(0, call.limit), false)
        }
        case 'slack.thread': {
          const page = messages(threads, threadKey(call.channel, call.ts))
          return page === undefined ? undefined : fitted(page, true)
        }
        case 'slack.user': {
          if (users === null) return undefined
          return Object.hasOwn(users, call.id) ? { id: call.id, name: users[call.id] ?? '' } : null
        }
      }
    },
  }
}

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

const bytes = (value: Json) => Buffer.byteLength(JSON.stringify(value), 'utf8')
