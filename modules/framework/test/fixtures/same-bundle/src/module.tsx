// A small module the Swift tests run as one bundle on a Bifrost with Slack and on one without. It
// looks for a word in a channel's newest messages. same-bundle.ts builds it with a client made
// against a test baseline of v1.7.0's surface, which had no Slack, so bifrost.slack.history is
// only there when the Bifrost it runs on lists it. Where it's there, the module reads the channel
// and keeps what it read. Where it isn't, the module searches only the messages it already loaded,
// kept from an earlier read, and its panel says that's all it searched. A read that's refused is
// shown as it is and nothing falls back, as a call Bifrost has but won't allow isn't a missing
// one. It logs a line for each step saying what it saw, which the Swift tests read from the
// host's log, while they count the calls themselves as each one reaches Bifrost.
import { useLayoutEffect, useSyncExternalStore } from 'react'

import { BifrostCallError, Panels, Stack, Text, bifrost, render } from '../../../../src/index.ts'
import type { Json } from '../../../../src/index.ts'

type Fields = Record<string, Json>

// The channel sample-data.json lists as chosen, the word the module looks for, and the storage
// key it keeps its last read under.
const channel = 'C0123ABCD'
const word = 'release'
const keptKey = 'read-messages'

function report(step: string, fields: Fields): void {
  console.log(`same-bundle ${JSON.stringify({ step, ...fields })}`)
}

interface Searched {
  // What the search covered, which the panel says first.
  readonly scope: string
  // The texts that hold the word, or null when nothing could be searched.
  readonly matches: readonly string[] | null
}

// The texts of the messages that hold the word, whatever its case. A kept value that isn't a
// message with a text is left out.
function matching(messages: readonly unknown[]): string[] {
  return messages.flatMap(message => {
    const text = (message as { readonly text?: unknown } | null)?.text
    return typeof text === 'string' && text.toLowerCase().includes(word) ? [text] : []
  })
}

// What the panel says the fallback searched, which is only the messages kept from an earlier read.
function savedScope(count: number): string {
  if (count === 0) return 'Slack unavailable. No saved messages to search.'
  if (count === 1) return 'Slack unavailable. Searched 1 saved message.'
  return `Slack unavailable. Searched ${count} saved messages.`
}

async function search(): Promise<Searched> {
  const history = bifrost.slack.history
  report('client', {
    history: typeof history === 'function',
    listed: 'history' in bifrost.slack,
    revision: bifrost.host.revision('slack') ?? null,
  })
  if (history === undefined) {
    const kept = await bifrost.storage.get(keptKey)
    const loaded = Array.isArray(kept) ? kept : []
    report('fallback', { count: loaded.length })
    return {
      scope: savedScope(loaded.length),
      matches: loaded.length === 0 ? null : matching(loaded),
    }
  }
  let messages: readonly unknown[]
  try {
    messages = (await history(channel, { limit: 10 })).messages
  } catch (error) {
    const code = error instanceof BifrostCallError ? error.code : null
    report('read', { ok: false, code, callError: error instanceof BifrostCallError })
    return { scope: `Couldn't read the channel: ${code ?? 'no code'}.`, matches: null }
  }
  report('read', { ok: true, count: messages.length })
  await bifrost.storage.set(keptKey, messages as unknown as Json)
  return {
    scope: `Searched the newest ${messages.length} messages in the channel.`,
    matches: matching(messages),
  }
}

// What the search found lives outside React, so it runs once at load whether or not the panel is
// open. show resolves once the panel has drawn it, so its batch has gone to Bifrost before the
// done line, or after a second when no panel draws it.
let shown: Searched | null = null
const listeners = new Set<() => void>()
let drawn: (() => void) | null = null

function subscribe(listener: () => void): () => void {
  listeners.add(listener)
  return () => {
    listeners.delete(listener)
  }
}

function show(searched: Searched): Promise<void> {
  shown = searched
  const drawnNow = new Promise<void>(resolve => {
    drawn = resolve
  })
  for (const listener of listeners) listener()
  return Promise.race([drawnNow, new Promise<void>(resolve => setTimeout(resolve, 1000))])
}

function found(matches: readonly string[]): string {
  if (matches.length === 0) return `None of them mention ${word}.`
  if (matches.length === 1) return `One of them mentions ${word}.`
  return `${matches.length} of them mention ${word}.`
}

function Results() {
  const searched = useSyncExternalStore(subscribe, () => shown)
  useLayoutEffect(() => {
    drawn?.()
    drawn = null
  })
  if (searched === null) return <Text>{`Searching for ${word}.`}</Text>
  return (
    <Stack gap={8}>
      <Text>{searched.scope}</Text>
      {searched.matches !== null && <Text>{found(searched.matches)}</Text>}
      {searched.matches?.map(text => (
        <Text key={text}>{text}</Text>
      ))}
    </Stack>
  )
}

async function run(): Promise<void> {
  try {
    await show(await search())
  } catch (error) {
    report('failed', { message: error instanceof Error ? error.message : String(error) })
  }
  report('done', {})
}

render(<Panels panels={{ main: () => <Results /> }} />)
void run()
