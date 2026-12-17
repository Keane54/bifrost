// The good fixture one step on, for withOptions: its slack.history takes cursor from slack 2 and
// since from slack 3, in its { } group, as a later Bifrost might add them, while the release
// table's frozen baseline still has slack at 1. Each step is written into a copy of the fixture,
// read by the spec checker and planned against the lock the step before made, as the generator
// plans a branch against main, so the lock is the generator's own, and the good fixture and every
// test that reads it stay as they are.
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { loadSpecs } from '../src/check.ts'
import { readLock } from '../src/lock.ts'
import type { Lock } from '../src/lock.ts'
import { planLock } from '../src/plan.ts'
import type { Specs } from '../src/spec.ts'

const good = join(import.meta.dirname, 'fixtures', 'good')

// What each step adds to slack.history, in order: an arg, the client signature that takes it and
// the doc that says what it does.
const steps = [
  {
    args: { cursor: { format: 'ts', optional: true } },
    client: 'history(channel, { limit, cursor })',
    doc: ['The channel\'s newest messages, newest first, up to limit of them, or with cursor the',
      'ones before that message.'],
  },
  {
    args: { since: { type: 'time', optional: true } },
    client: 'history(channel, { limit, cursor, since })',
    doc: ['The channel\'s newest messages, newest first, up to limit of them, or with cursor the',
      'ones before that message, and with since none from before then.'],
  },
]

// JSON with anything outside ASCII as a \u escape, as the checker wants a spec, since
// JSON.stringify writes the fixture's look-alike characters as they are.
const ascii = (json: string) => json.replace(/[^\x00-\x7f]/g, char =>
  `\\u${(char.codePointAt(0) ?? 0).toString(16).padStart(4, '0')}`)

export interface Later {
  readonly specs: Specs
  readonly lock: Lock
}

export function laterFixture(): Later {
  const temp = mkdtempSync(join(tmpdir(), 'bifrost-protocol-later-'))
  try {
    let lock = readLock(readFileSync(join(good, 'wire.lock.json'), 'utf8'))
    const slack = JSON.parse(readFileSync(join(good, 'capabilities', 'slack.json'), 'utf8'))
    let specs = loadSpecs(good)
    for (const [place, step] of steps.entries()) {
      const history = slack.calls['slack.history']
      Object.assign(history.args, step.args)
      history.client = step.client
      history.doc = step.doc
      const folder = join(temp, String(place))
      cpSync(good, folder, { recursive: true })
      writeFileSync(join(folder, 'capabilities', 'slack.json'), ascii(JSON.stringify(slack)))
      specs = loadSpecs(folder)
      const plan = planLock(lock, specs)
      if (plan.breaches.length > 0) throw new Error(plan.breaches.join('\n'))
      lock = plan.lock
    }
    return { specs, lock }
  } finally {
    rmSync(temp, { recursive: true, force: true })
  }
}
