// A small module built from the unreleased Slack and links SDK at eb0222a9, the last commit before
// the router rewrite, and kept compiled, so a newer Bifrost's router and block checks can be held
// to what that client sends and draws. It makes its calls through the public client one at a time,
// then writes a log line for each one saying what the client gave back or threw. The Swift test
// reads those lines from the host's log, which never passes through the router. The panel draws a
// SourceLink to the newest message the module read, and one to a web page, so both kinds go
// through Bifrost's block checks.
import {
  BifrostCallError,
  Panels,
  SourceLink,
  Stack,
  Text,
  bifrost,
  render,
} from '@bifrost-modules/module-framework'
import type { Json, SlackRef } from '@bifrost-modules/module-framework'
import { useLayoutEffect, useSyncExternalStore } from 'react'

type Fields = Record<string, Json>

// The channel sample-data.json lists as chosen, and one it doesn't.
const channel = 'C0123ABCD'
const notChosen = 'C0999ZZZZ'
const about = 'https://example.com/'

function report(step: string, fields: Fields): void {
  console.log(`old-client ${JSON.stringify({ step, ...fields })}`)
}

// What the client threw, with whether it was the SDK's own error, as a module branches on that.
function refused(error: unknown): Fields {
  return {
    ok: false,
    code: error instanceof BifrostCallError ? error.code : null,
    callError: error instanceof BifrostCallError,
    name: error instanceof Error ? error.name : null,
    message: error instanceof Error ? error.message : String(error),
  }
}

async function attempt(run: () => Promise<Json>): Promise<Fields> {
  try {
    return { ok: true, value: await run() }
  } catch (error) {
    return refused(error)
  }
}

// The link to the newest message lives outside React, so the checks can run once at load whether
// or not the panel is open. show resolves once the panel has drawn it, so its batch has gone to
// Bifrost before the done line, or after a second when no panel draws it.
let newest: SlackRef | null = null
const listeners = new Set<() => void>()
let drawn: (() => void) | null = null

function subscribe(listener: () => void): () => void {
  listeners.add(listener)
  return () => {
    listeners.delete(listener)
  }
}

function show(ref: SlackRef): Promise<void> {
  newest = ref
  const shown = new Promise<void>(resolve => {
    drawn = resolve
  })
  for (const listener of listeners) listener()
  return Promise.race([shown, new Promise<void>(resolve => setTimeout(resolve, 1000))])
}

function Links() {
  const ref = useSyncExternalStore(subscribe, () => newest)
  useLayoutEffect(() => {
    drawn?.()
    drawn = null
  })
  return (
    <Stack gap={8}>
      <Text>{ref === null ? 'Checking' : 'Read the newest message'}</Text>
      {ref !== null && <SourceLink label="Open the newest message" slack={ref} />}
      <SourceLink label="About this check" href={about} />
    </Stack>
  )
}

async function run(): Promise<void> {
  report(
    'channels',
    await attempt(async () => (await bifrost.slack.channels()) as unknown as Json),
  )

  // An old default: a history read that leaves limit out gets 30 messages.
  try {
    const page = await bifrost.slack.history(channel)
    report('history-default', {
      ok: true,
      count: page.messages.length,
      ts: page.messages.map(message => message.ts),
      fetchedAt: page.fetchedAt,
      pending: page.pending,
    })
  } catch (error) {
    report('history-default', refused(error))
  }

  // An explicit value, and an answer the module consumes and acts on: it links to the newest
  // message, in its thread, and looks up who wrote it.
  let author: string | null = null
  let read = false
  try {
    const page = await bifrost.slack.history(channel, { limit: 2 })
    report('history-explicit', { ok: true, value: page as unknown as Json })
    const [first] = page.messages
    if (first !== undefined) {
      read = true
      author = first.user
      await show({ channel, ts: first.ts, thread: first.threadTs })
    }
  } catch (error) {
    report('history-explicit', refused(error))
  }
  if (!read || author === null) {
    report('user', { ok: false, code: 'skipped' })
  } else {
    const id = author
    report('user', await attempt(async () => (await bifrost.slack.user(id)) as unknown as Json))
  }

  // Native policy: a channel the user didn't choose for the module.
  report(
    'not-chosen',
    await attempt(async () => (await bifrost.slack.history(notChosen)) as unknown as Json),
  )

  // A permission refusal: the manifest doesn't ask for read-sessions.
  report('refusal', await attempt(async () => (await bifrost.sessions()) as unknown as Json))
  report('done', {})
}

render(<Panels panels={{ main: () => <Links /> }} />)
void run()
