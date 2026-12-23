// A small module built from the SDK source in v1.7.0 and kept compiled, so a newer Bifrost's router
// can be checked against what that client sends and how it reads the answers. It makes its calls
// through the public client one at a time, then writes a log line for each one saying what the
// client gave back or threw. The Swift test reads those lines from the host's log, which never
// passes through the router, so a router that answered wrongly can't also vouch for itself. The
// panel shows the heading the module worked out from the sessions answer.
import { BifrostCallError, Panels, Text, bifrost, render } from '@bifrost-modules/module-framework'
import type { Json } from '@bifrost-modules/module-framework'
import { useLayoutEffect, useSyncExternalStore } from 'react'

type Fields = Record<string, Json>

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

// What the client gave back, with its type, as notify and storage.set resolve with undefined,
// which JSON can't hold.
async function attempt(run: () => Promise<Json | void>): Promise<Fields> {
  try {
    const value = await run()
    return { ok: true, type: typeof value, value: value ?? null }
  } catch (error) {
    return refused(error)
  }
}

// The panel's heading lives outside React, so the checks can run once at load whether or not the
// panel is open. show resolves once the panel has drawn the new heading, so its batch has gone to
// Bifrost before the done line, or after a second when no panel draws it.
let heading = 'Checking'
const listeners = new Set<() => void>()
let drawn: (() => void) | null = null

function subscribe(listener: () => void): () => void {
  listeners.add(listener)
  return () => {
    listeners.delete(listener)
  }
}

function show(text: string): Promise<void> {
  heading = text
  const shown = new Promise<void>(resolve => {
    drawn = resolve
  })
  for (const listener of listeners) listener()
  return Promise.race([shown, new Promise<void>(resolve => setTimeout(resolve, 1000))])
}

function Summary() {
  const text = useSyncExternalStore(subscribe, () => heading)
  useLayoutEffect(() => {
    drawn?.()
    drawn = null
  })
  return <Text>{text}</Text>
}

async function run(): Promise<void> {
  // An old default: a key that holds nothing reads as null.
  report('storage-default', await attempt(() => bifrost.storage.get('never-set')))

  // An old default: a job that leaves json out is a text job.
  let fields: Fields
  try {
    const answer = await bifrost.job({ prompt: 'Name the colour of the sky.' })
    fields = { ok: true, kind: 'text' in answer ? 'text' : 'json', value: answer }
  } catch (error) {
    fields = refused(error)
  }
  report('job-default', fields)

  // Explicit values: an input and json set to true.
  try {
    const answer = await bifrost.job({
      prompt: 'Describe the sky as JSON.',
      input: 'A clear day.',
      json: true,
    })
    fields = { ok: true, kind: 'json' in answer ? 'json' : 'text', value: answer }
  } catch (error) {
    fields = refused(error)
  }
  report('job-explicit', fields)

  // An answer the module consumes and acts on: it picks out the sessions that need you, shows
  // them in the panel, sends a notification about them with no body, which is another old
  // default, and keeps their names in storage.
  let waiting: string[] | null = null
  try {
    const sessions = await bifrost.sessions()
    waiting = sessions.filter(session => session.state === 'needs-you').map(each => each.name)
    report('sessions', { ok: true, value: sessions as unknown as Json })
  } catch (error) {
    report('sessions', refused(error))
  }
  if (waiting === null) {
    report('notify', { ok: false, code: 'skipped' })
    report('storage-roundtrip', { ok: false, code: 'skipped' })
  } else {
    const names = waiting
    const title = `${names.length} sessions need you: ${names.join(', ')}`
    await show(title)
    report('notify', { ...(await attempt(() => bifrost.notify(title))), title })
    report(
      'storage-roundtrip',
      await attempt(async () => {
        await bifrost.storage.set('needs-you', names)
        return bifrost.storage.get('needs-you')
      }),
    )
  }

  // A permission refusal: the manifest doesn't ask for read-usage.
  report('refusal', await attempt(async () => (await bifrost.usage()) as unknown as Json))
  report('done', {})
}

render(<Panels panels={{ main: () => <Summary /> }} />)
void run()
