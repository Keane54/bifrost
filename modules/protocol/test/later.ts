// The good fixture one step on, for withOptions: its slack.history takes cursor from slack 2 and
// since from slack 3, and its board.cards takes limit from board 2, each in the call's { } group,
// as a later Bifrost might add them, while the release table's frozen baseline still has slack and
// board at 1. notes.list, which came in with notes 2, above the baseline's notes 1, takes after
// from notes 3, so a call a module can't count on gains an option of its own. board.cards is a
// call the framework itself doesn't know, so a test harness that plays an older Bifrost reads its
// args only from the inventory, where slack.history's go through the framework's own parse as
// well. slack 2 also gives each SlackMessage its reactions, the first answer field that came later
// than its type. Each step is written into a copy of the fixture, read by the spec
// checker and planned against the lock the step before made, as the generator plans a branch
// against main, so the lock is the generator's own, and the good fixture and every test that reads
// it stay as they are.
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { loadSpecs } from '../src/check.ts'
import type { Lock } from '../src/lock.ts'
import { readLock } from '../src/lock.ts'
import { planLock } from '../src/plan.ts'
import { nothingReleased } from '../src/released.ts'
import type { Specs } from '../src/spec.ts'

const good = join(import.meta.dirname, 'fixtures', 'good')

// A call as a spec has it, for a step to change.
interface SpecCall {
  args: Record<string, unknown>
  client: string
  doc: string[]
}

// The answer fields that come with a step, by the spec file and the type, each with a key only that
// type has, its form, and the value it has in the spec's samples and examples and for a sample file
// from before it.
interface SpecField {
  beside: string
  name: string
  form: unknown
  sample: unknown
}
const reactions = { beside: 'threadTs', name: 'reactions', form: { int: [0, 1000] }, sample: 0 }
const fields: { [file: string]: { [type: string]: SpecField } }[] = [
  { slack: { SlackMessage: reactions } },
]

interface SpecType {
  fields: Record<string, unknown>
  sample?: Record<string, unknown>
}

interface SpecFile {
  calls: Record<string, SpecCall>
  types: Record<string, SpecType>
  samples: unknown
  examples: unknown
}

// The value with the field given to each object that has the key beside it.
function withField(value: unknown, field: SpecField): unknown {
  if (Array.isArray(value)) return value.map(item => withField(item, field))
  if (typeof value !== 'object' || value === null) return value
  const within = Object.entries(value).map(([key, item]) => [key, withField(item, field)])
  const own = Object.hasOwn(value, field.beside) ? { [field.name]: field.sample } : {}
  return { ...Object.fromEntries(within), ...own }
}

// What each step changes, in order, by the spec file it's in and the call.
const steps: { [file: string]: { [wire: string]: (call: SpecCall) => void } }[] = [
  {
    slack: {
      'slack.history': call => {
        call.args.cursor = { format: 'ts', optional: true }
        call.client = 'history(channel, { limit, cursor })'
        call.doc = [
          "The channel's newest messages, newest first, up to limit of them, or with",
          'cursor the ones before that message.',
        ]
      },
    },
    board: {
      'board.cards': call => {
        call.args.limit = { int: [1, 50], optional: true }
        call.client = 'cards({ filter, limit })'
        call.doc = [
          'The cards on the board, top first, up to limit of them, which a module can',
          'pass any filter to.',
        ]
      },
    },
  },
  {
    notes: {
      'notes.list': call => {
        call.args.after = { format: 'noteId', optional: true }
        call.client = 'list({ limit, after })'
        call.doc = [
          'The notes, newest first, up to limit of them, or with after the ones after',
          'it.',
        ]
      },
    },
    slack: {
      'slack.history': call => {
        call.args.since = { type: 'time', optional: true }
        call.client = 'history(channel, { limit, cursor, since })'
        call.doc = [
          "The channel's newest messages, newest first, up to limit of them, or with",
          'cursor the ones before that message, and with since none from before then.',
        ]
      },
    },
  },
]

// JSON with anything outside ASCII as a \u escape, as the checker wants a spec, since
// JSON.stringify writes the fixture's look-alike characters as they are.
const ascii = (json: string) =>
  json.replace(
    /[\x80-\uffff]/g,
    char => `\\u${(char.codePointAt(0) ?? 0).toString(16).padStart(4, '0')}`,
  )

export interface Later {
  readonly specs: Specs
  readonly lock: Lock
}

export function laterFixture(): Later {
  const temp = mkdtempSync(join(tmpdir(), 'bifrost-protocol-later-'))
  try {
    let lock = readLock(readFileSync(join(good, 'wire.lock.json'), 'utf8'))
    const read = (file: string) =>
      JSON.parse(readFileSync(join(good, 'capabilities', `${file}.json`), 'utf8'))
    const changed: { [file: string]: SpecFile } = {}
    let specs = loadSpecs(good)
    for (const [place, step] of steps.entries()) {
      for (const [file, calls] of Object.entries(step)) {
        changed[file] ??= read(file)
        for (const [wire, change] of Object.entries(calls)) change(changed[file].calls[wire])
      }
      for (const [file, types] of Object.entries(fields[place] ?? {})) {
        const spec = changed[file]
        for (const [type, field] of Object.entries(types)) {
          spec.types[type].fields[field.name] = field.form
          spec.types[type].sample = { [field.name]: field.sample }
          spec.samples = withField(spec.samples, field)
          spec.examples = withField(spec.examples, field)
        }
      }
      const folder = join(temp, String(place))
      cpSync(good, folder, { recursive: true })
      for (const [file, spec] of Object.entries(changed)) {
        writeFileSync(join(folder, 'capabilities', `${file}.json`), ascii(JSON.stringify(spec)))
      }
      specs = loadSpecs(folder)
      const plan = planLock(lock, specs, nothingReleased)
      if (plan.breaches.length > 0) throw new Error(plan.breaches.join('\n'))
      lock = plan.lock
    }
    return { specs, lock }
  } finally {
    rmSync(temp, { recursive: true, force: true })
  }
}
