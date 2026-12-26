// Tests the spec checker. The good fixture passes: a storage spec as Task 3 describes it, the
// design's slack.json with the examples it needs, a notes spec for the forms those two don't use,
// and a board spec whose samples are all the file's values. Each bad case changes one thing in a
// copy of it, written to a folder of its own, and names every problem that change gives, so a case
// can't pass on the back of another problem or hide one it causes. Vitest runs this file as it is:
// pnpm exec vitest run protocol/test/check.test.ts, from modules/.
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterAll, describe, test } from 'vitest'

import type { Problem } from '../src/check.ts'
import { loadSpecs, problemLine, SpecError } from '../src/check.ts'
import { isSafePattern, parsePattern } from '../src/pattern.ts'

const good = join(import.meta.dirname, 'fixtures', 'good')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

const emDash = String.fromCodePoint(0x2014)
const rlo = String.fromCodePoint(0x202e)
const zeroWidth = String.fromCodePoint(0x200b)

// A parsed file as a case changes it, which is often into a shape the checker refuses, as that's
// what the case tests, so it's left loose.
// biome-ignore lint/suspicious/noExplicitAny: a case changes it into shapes the checker refuses
type Loose = any

// The fixture's files by path, parsed, for a case to change as it likes.
type Files = Record<string, Loose>

function goodFiles(): Files {
  const read = (path: string) => JSON.parse(readFileSync(join(good, path), 'utf8'))
  const files: Files = { 'core.json': read('core.json') }
  for (const entry of readdirSync(join(good, 'capabilities'))) {
    files[`capabilities/${entry}`] = read(`capabilities/${entry}`)
  }
  return files
}

// JSON with anything outside ASCII as an escape, as a spec has to hold it.
const ascii = (text: string) =>
  text.replace(/[\x80-\uffff]/g, char => `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`)

let folders = 0

// Writes the files to a new folder and gives its path. raw gives a file's text as it is.
function write(files: Files, raw: Record<string, string> = {}): string {
  const root = join(scratch, String(folders++))
  mkdirSync(join(root, 'capabilities'), { recursive: true })
  for (const [path, value] of Object.entries(files)) {
    if (value !== undefined) writeFileSync(join(root, path), ascii(JSON.stringify(value, null, 2)))
  }
  for (const [path, text] of Object.entries(raw)) writeFileSync(join(root, path), text)
  return root
}

function problems(root: string): Problem[] {
  try {
    loadSpecs(root)
  } catch (error) {
    if (error instanceof SpecError) return error.problems
    throw error
  }
  return []
}

// What the checker says about a since it finds, as wire.lock.json holds them now. Only some
// objects ever took one, so it never says the object did.
const sinceHeld = "the generator keeps each item's revision in wire.lock.json"

const core = (files: Files) => files['core.json']
const storage = (files: Files) => files['capabilities/storage.json']
const notes = (files: Files) => files['capabilities/notes.json']
const slack = (files: Files) => files['capabilities/slack.json']

// One change to the good fixture and every problem it gives: the one at file, path and message,
// and any the same change causes elsewhere.
interface BadCase {
  name: string
  change: (files: Files) => void
  raw?: (files: Files) => Record<string, string>
  file: string
  path: string
  message: string
  more?: Problem[]
}

// What the checker says about the first character outside ASCII in a file's raw text.
function rawProblem(text: string): string {
  const at = text.search(/[\x80-\uffff]/)
  const before = text.slice(0, at).split('\n')
  const code = (text.codePointAt(at) ?? 0).toString(16).toUpperCase().padStart(4, '0')
  return (
    `holds U+${code} at line ${before.length}, column ${(before.at(-1) ?? '').length + 1}, ` +
    'which needs to be written as a \\u escape'
  )
}

// What the checker says about an arg that holds what a permission targets and has no target, about
// one that only has it somewhere inside, about one that can be left out, and about a permission
// whose target doesn't say which args it's for.
const untargeted =
  'is a "channel", which "slack-read" targets, so it needs "target": "slack-read", or, if it ' +
  'never had one, "target": null with a "whyNoTarget"'
const heldInside =
  'holds a "channel", which "slack-read" targets and can only check as an arg of its own, so ' +
  'make it one, or, if it never had a target, say "target": null with a "whyNoTarget"'
// The same two where the call doesn't need the permission, which the router checks nothing for.
const unneeded =
  'is a "channel", which "slack-read" targets, so the call needs "permission": "slack-read" and ' +
  'the arg "target": "slack-read", or, if it never had a target, the arg "target": null with a ' +
  '"whyNoTarget"'
const unneededInside =
  'holds a "channel", which "slack-read" targets and can only check as an arg of its own in a ' +
  'call with "permission": "slack-read", so make it that, or, if it never had a target, say ' +
  '"target": null with a "whyNoTarget"'
const unneededTarget =
  'is "slack-read", which the call doesn\'t need, so it would run with "slack-read" off: say ' +
  '"permission": "slack-read", or, if the arg never had a target, "target": null with a ' +
  '"whyNoTarget"'
const noFormat =
  "needs a format, as calls need this permission and it's how the checker finds the args to hold " +
  'to it'
const optionalTarget = (arg: string): Problem => ({
  file: 'capabilities/slack.json',
  path: `calls["slack.history"].args.${arg}`,
  message: "an arg with a target can't be optional, as nothing checks a call that leaves it out",
})

// A channel the router checks against what the user chose for slack-read.
const checkedChannel = { format: 'channel', target: 'slack-read' }

// A permission with no target, and a new call that takes a channel with nothing to check it, a copy
// of slack.history with the parts given instead and the examples a call needs.
const readNames = { tier: 'standard', approved: '2026-12-09', title: 'Read names' }
function peek(files: Files, parts: Loose): void {
  const { calls, examples } = slack(files)
  const { sample: _, ...history } = structuredClone(calls['slack.history'])
  const args: Loose = parts.args ?? { channel: { format: 'channel' } }
  calls['slack.peek'] = { ...history, client: 'peek(channel)', ...parts, args }
  const given = Object.entries<Loose>(args).map(([name, form]) => {
    return [name, form.list === undefined ? 'C0123ABCD' : ['C0123ABCD']]
  })
  const answer = { fetchedAt: null, pending: false, messages: [] }
  examples.push(
    { call: 'slack.peek', args: Object.fromEntries(given), answer },
    { call: 'slack.peek', args: {}, refused: 'bad-input' },
  )
}
// Every call says it needs slack-read, as a call has to once the spec has a second permission.
function needSlackRead(files: Files): void {
  for (const call of Object.values<Loose>(slack(files).calls)) call.permission = 'slack-read'
}

const unknownKeys: [string, string, string, (files: Files) => Record<string, unknown>][] = [
  ['core.json', 'colour', 'core.json', files => core(files)],
  [
    'core.json',
    'refusals["bad-input"].colour',
    'a refusal',
    files => core(files).refusals['bad-input'],
  ],
  ['core.json', 'limits.callBurst.colour', 'a value limit', files => core(files).limits.callBurst],
  ['core.json', 'buckets.calls.colour', 'a bucket', files => core(files).buckets.calls],
  ['capabilities/storage.json', 'colour', 'a spec', files => storage(files)],
  [
    'capabilities/slack.json',
    'permissions["slack-read"].colour',
    'a permission',
    files => slack(files).permissions['slack-read'],
  ],
  [
    'capabilities/slack.json',
    'permissions["slack-read"].target.colour',
    'a target',
    files => slack(files).permissions['slack-read'].target,
  ],
  [
    'capabilities/slack.json',
    'limits.slackHistory.colour',
    'a range limit',
    files => slack(files).limits.slackHistory,
  ],
  [
    'capabilities/storage.json',
    'buckets.sets.colour',
    'a bucket',
    files => storage(files).buckets.sets,
  ],
  [
    'capabilities/storage.json',
    'refusals["storage-full"].colour',
    'a refusal',
    files => storage(files).refusals['storage-full'],
  ],
  [
    'capabilities/slack.json',
    'types.SlackPage.colour',
    'a type',
    files => slack(files).types.SlackPage,
  ],
  [
    'capabilities/slack.json',
    'types.SlackMessage.fields.text.colour',
    'a kept form',
    files => slack(files).types.SlackMessage.fields.text,
  ],
  [
    'capabilities/slack.json',
    'calls["slack.history"].colour',
    'a call',
    files => slack(files).calls['slack.history'],
  ],
  [
    'capabilities/slack.json',
    'calls["slack.history"].table.colour',
    'a table',
    files => slack(files).calls['slack.history'].table,
  ],
  [
    'capabilities/slack.json',
    'calls["slack.history"].args.limit.colour',
    'an int form',
    files => slack(files).calls['slack.history'].args.limit,
  ],
  [
    'capabilities/slack.json',
    'calls["slack.history"].sample.colour',
    'a sample',
    files => slack(files).calls['slack.history'].sample,
  ],
  [
    'capabilities/slack.json',
    'calls["slack.history"].sample.shape.colour',
    'a map form',
    files => slack(files).calls['slack.history'].sample.shape,
  ],
  [
    'capabilities/slack.json',
    'calls["slack.history"].sample.shape.map.colour',
    'a map',
    files => slack(files).calls['slack.history'].sample.shape.map,
  ],
  [
    'capabilities/slack.json',
    'calls["slack.history"].sample.shape.map.value.colour',
    'a list form',
    files => slack(files).calls['slack.history'].sample.shape.map.value,
  ],
  [
    'capabilities/slack.json',
    'examples[0].colour',
    'an example',
    files => slack(files).examples[0],
  ],
  [
    'capabilities/storage.json',
    'examples[4].args.key.colour',
    'a $repeat',
    files => storage(files).examples[4].args.key,
  ],
]

// A pattern outside the grammar, put in slack's user format, and why it's refused.
const badPatterns: [string, string, string][] = [
  ['a dot', '[UW].{8,12}', '"." isn\'t in the grammar'],
  ['a bar', 'U|W', '"|" isn\'t in the grammar'],
  [
    'a \\d',
    '[UW]\\d{8,12}',
    '"\\d" isn\'t taken, as only a regex\'s special characters can be escaped',
  ],
  ['a plus', '[UW][A-Z0-9]+', '"+" isn\'t in the grammar'],
  ['a group', '([UW])[A-Z0-9]{8,12}', '"(" isn\'t in the grammar'],
  ['an anchor', '^[UW][A-Z0-9]{8,12}$', '"^" isn\'t in the grammar'],
  [
    'a non-ASCII class',
    `[UW${String.fromCodePoint(0xc9)}][A-Z0-9]{8,12}`,
    "U+00C9 isn't printable ASCII",
  ],
  [
    'a varying count before a character it also takes',
    '[UW][A-Z0-9]{8,12}A',
    'atom 2 repeats a varying number of times and atom 3 after it can take the same character, ' +
      'so a match could stop in more than one place',
  ],
  [
    'a count past the most',
    '[UW][A-Z0-9]{8,1001}',
    "{8,1001} isn't a count from a lowest to a highest of 1 to 1000",
  ],
  [
    'a pattern that can match nothing',
    '[UW]{0,1}[A-Z0-9]{0,12}',
    'the pattern can match an empty string',
  ],
  [
    'an escape the u flag refuses',
    '[UW]\\-[A-Z0-9]{8,12}',
    '"\\-" isn\'t taken, as only a regex\'s special characters can be escaped',
  ],
]

const badCases: BadCase[] = [
  ...unknownKeys.map(
    ([file, path, what, at]): BadCase => ({
      name: `an unknown key at ${file}: ${path}`,
      change: files => {
        at(files).colour = 'red'
      },
      file,
      path,
      message: `isn't a key ${what} takes`,
    }),
  ),

  // A name two specs both define, or a spec and core.json. The specs are read in core.json's
  // order (storage, notes, slack), so the second definition is the one refused.
  {
    name: 'a format two specs define',
    change: files => {
      slack(files).formats.noteId = 'N[0-9]{6}'
    },
    file: 'capabilities/slack.json',
    path: 'formats.noteId',
    message: '"noteId" is already a format in capabilities/notes.json',
  },
  {
    name: 'an enum two specs define',
    change: files => {
      slack(files).enums = { NoteState: ['draft'] }
    },
    file: 'capabilities/slack.json',
    path: 'enums.NoteState',
    message: '"NoteState" is already an enum in capabilities/notes.json',
  },
  {
    name: 'a type two specs define',
    change: files => {
      slack(files).types.NoteCard = { fields: { label: 'string' } }
    },
    file: 'capabilities/slack.json',
    path: 'types.NoteCard',
    message: '"NoteCard" is already a type in capabilities/notes.json',
  },
  {
    name: "a type with an enum's name",
    change: files => {
      slack(files).types.NoteState = { fields: { label: 'string' } }
    },
    file: 'capabilities/slack.json',
    path: 'types.NoteState',
    message: '"NoteState" is already an enum in capabilities/notes.json',
  },
  {
    name: 'a limit two specs define',
    change: files => {
      slack(files).limits.setBurst = { value: 1 }
    },
    file: 'capabilities/slack.json',
    path: 'limits.setBurst',
    message: '"setBurst" is already a limit in capabilities/storage.json',
  },
  {
    name: 'a limit core.json defines',
    change: files => {
      storage(files).limits.callBurst = { value: 1 }
    },
    file: 'capabilities/storage.json',
    path: 'limits.callBurst',
    message: '"callBurst" is already a limit in core.json',
  },
  {
    name: 'a refusal two specs define',
    change: files => {
      slack(files).refusals['note-locked'] = { approved: '2026-12-16', message: 'Locked.' }
    },
    file: 'capabilities/slack.json',
    path: 'refusals["note-locked"]',
    message: '"note-locked" is already a refusal in capabilities/notes.json',
  },
  {
    name: 'a refusal the host gives',
    change: files => {
      storage(files).refusals['bad-call'] = { approved: '2026-12-16', message: 'Bad.' }
    },
    file: 'capabilities/storage.json',
    path: 'refusals["bad-call"]',
    message: '"bad-call" is already a refusal in core.json',
  },
  {
    name: 'a permission two specs define',
    change: files => {
      slack(files).permissions['notes-read'] = {
        tier: 'standard',
        approved: '2026-12-16',
        title: 'Read notes',
      }
      // With two permissions, each call has to name the one it needs.
      for (const call of Object.values<Loose>(slack(files).calls)) call.permission = 'slack-read'
    },
    file: 'capabilities/slack.json',
    path: 'permissions["notes-read"]',
    message: '"notes-read" is already a permission in capabilities/notes.json',
  },
  {
    name: 'a call two specs define',
    change: files => {
      slack(files).calls['storage.set'] = structuredClone(slack(files).calls['slack.user'])
    },
    file: 'capabilities/slack.json',
    path: 'calls["storage.set"]',
    message: '"storage.set" is already a call in capabilities/storage.json',
    more: [
      {
        file: 'capabilities/slack.json',
        path: 'calls["storage.set"]',
        message: 'a call needs an example that answers',
      },
      {
        file: 'capabilities/slack.json',
        path: 'calls["storage.set"]',
        message: "a call needs an example that's refused",
      },
      {
        file: 'capabilities/slack.json',
        path: 'calls["storage.set"].client',
        message: '"user" is already the client name of "slack.user"',
      },
    ],
  },
  {
    name: 'a bucket two specs define',
    change: files => {
      slack(files).buckets = { sets: { burst: 'slackHistoryDefault', perSecond: 'callBurst' } }
    },
    file: 'capabilities/slack.json',
    path: 'buckets.sets',
    message: '"sets" is already a bucket in capabilities/storage.json',
  },
  {
    name: 'a Swift name another type has',
    change: files => {
      notes(files).types.Note.swift = 'NoteCard'
    },
    file: 'capabilities/notes.json',
    path: 'types.Note.swift',
    message: '"NoteCard" is already a type in capabilities/notes.json',
  },
  {
    name: "a permission's Swift case another permission has",
    change: files => {
      notes(files).permissions['notes-tidy'].swift = 'notesRead'
    },
    file: 'capabilities/notes.json',
    path: 'permissions["notes-tidy"].swift',
    message: '"notesRead" is already a permission\'s Swift case in capabilities/notes.json',
  },
  {
    name: "a refusal's Swift case core.json has",
    change: files => {
      storage(files).refusals['storage-full'].swift = 'moduleOff'
    },
    file: 'capabilities/storage.json',
    path: 'refusals["storage-full"].swift',
    message: '"moduleOff" is already a refusal\'s Swift case in core.json',
  },
  {
    name: "a Swift case that isn't a case name",
    change: files => {
      notes(files).permissions['notes-tidy'].swift = 'NotesTidy'
    },
    file: 'capabilities/notes.json',
    path: 'permissions["notes-tidy"].swift',
    message: "isn't a name a permission's Swift case can have",
  },
  {
    name: 'two refusal ids whose cases meet',
    change: files => {
      notes(files).refusals['notes-2locked'] = { approved: '2026-12-16', message: 'One.' }
      notes(files).refusals.notes2locked = { approved: '2026-12-16', message: 'Two.' }
      core(files).refusalOrder.push('notes-2locked', 'notes2locked')
    },
    file: 'capabilities/notes.json',
    path: 'refusals.notes2locked',
    message: '"notes2locked" is already a refusal\'s Swift case in capabilities/notes.json',
  },

  // A reference that doesn't resolve.
  {
    name: "a type that isn't there",
    change: files => {
      slack(files).calls['slack.history'].answer = 'SlackPages'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].answer',
    message: '"SlackPages" isn\'t "null", a primitive or a format, enum or type of this spec',
  },
  {
    name: "an enum that isn't there",
    change: files => {
      notes(files).calls['notes.tidy'].args.state.type = 'NoteStates'
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.tidy"].args.state.type',
    message: '"NoteStates" isn\'t a primitive or a format, enum or type of this spec',
  },
  {
    name: "a format that isn't there",
    change: files => {
      slack(files).calls['slack.history'].args.channel.format = 'chanel'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.channel.format',
    message: '"chanel" isn\'t a format of this spec',
  },
  {
    name: "a map key whose format isn't there",
    change: files => {
      slack(files).calls['slack.thread'].sample.shape.map.key = 'channel/stamp'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.thread"].sample.shape.map.key',
    message: 'needs to name a format of this spec, or two joined with "/"',
  },
  {
    name: "a limit that isn't there",
    change: files => {
      slack(files).calls['slack.history'].args.limit.int = 'slackHistoryMost'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.limit.int',
    message: '"slackHistoryMost" isn\'t a limit of this spec or core.json',
  },
  {
    name: 'a limit of the wrong kind',
    change: files => {
      notes(files).calls['notes.write'].args.title.text = 'noteRefill'
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"].args.title.text',
    message: '"noteRefill" is a seconds limit, where a value one is needed',
  },
  {
    name: "a time that doesn't say whether it's allowed or a wait",
    change: files => {
      delete storage(files).limits.storageWriteMost.time
    },
    file: 'capabilities/storage.json',
    path: 'limits.storageWriteMost',
    message: 'a seconds limit needs "time"',
  },
  {
    name: "a time that's neither allowed nor a wait",
    change: files => {
      storage(files).limits.storageWriteMost.time = 'most'
    },
    file: 'capabilities/storage.json',
    path: 'limits.storageWriteMost.time',
    message: 'needs to be "allowed" or "wait"',
  },
  {
    name: "a refill that's a time allowed",
    change: files => {
      notes(files).limits.noteRefill.time = 'allowed'
    },
    file: 'capabilities/notes.json',
    path: 'buckets.noteWrites.refillEvery',
    message:
      '"noteRefill" is an "allowed" time, where a refill is how long a call waits for its ' +
      'next token, so it needs "wait"',
  },
  {
    name: "a reviewOnly that isn't true",
    change: files => {
      storage(files).limits.storageWriteStep.reviewOnly = false
    },
    file: 'capabilities/storage.json',
    path: 'limits.storageWriteStep.reviewOnly',
    message: 'can only be true, or left out',
  },
  {
    name: "a manifest mark that isn't true",
    change: files => {
      storage(files).limits.storageWriteStep.manifest = false
    },
    file: 'capabilities/storage.json',
    path: 'limits.storageWriteStep.manifest',
    message: 'can only be true or "length", or left out',
  },
  {
    name: "a manifest's enum whose mark isn't true",
    change: files => {
      storage(files).enums = { Model: { values: ['big'], manifest: false } }
    },
    file: 'capabilities/storage.json',
    path: 'enums.Model.manifest',
    message: 'can only be true, as a plain list is a closed enum',
  },
  {
    name: "a manifest's enum that's open too",
    change: files => {
      storage(files).enums = { Model: { values: ['big'], manifest: true, open: true } }
    },
    file: 'capabilities/storage.json',
    path: 'enums.Model.open',
    message: "isn't a key a manifest's enum takes",
  },
  {
    name: "a manifest's enum with a value Swift can't name a case after",
    change: files => {
      storage(files).enums = { Model: { values: ['big-2'], manifest: true } }
    },
    file: 'capabilities/storage.json',
    path: 'enums.Model',
    message: 'needs to be a list of different values, each a name in lower camel case',
  },
  {
    name: "an answer that gives a manifest's enum",
    change: files => {
      notes(files).enums.Model = { values: ['big'], manifest: true }
      notes(files).types.Note.fields.model = 'Model'
      notes(files).types.Note.sample = { model: 'big' }
    },
    file: 'capabilities/notes.json',
    path: 'types.Note.fields.model',
    message: '"Model" is a manifest\'s, so no call can send or answer it',
  },
  {
    name: "a sample value for a field the type hasn't got",
    change: files => {
      notes(files).types.Note.sample = { colour: 'red' }
    },
    file: 'capabilities/notes.json',
    path: 'types.Note.sample.colour',
    message: "isn't a field of the type",
  },
  {
    name: "a sample value that isn't its field's shape",
    change: files => {
      notes(files).types.Note.sample = { pinned: 'yes' }
    },
    file: 'capabilities/notes.json',
    path: 'types.Note.sample.pinned',
    message: 'needs to be true or false',
  },
  // A module that can read a limit counts on it, so it can't be one that's only for review.
  {
    name: 'a limit modules can read that is only for review',
    change: files => {
      storage(files).limits.storageWriteStep.client = true
    },
    file: 'capabilities/storage.json',
    path: 'limits.storageWriteStep.reviewOnly',
    message: "can't go with client, as a module that can read a limit counts on it",
  },
  {
    name: "a bucket's limit that isn't there",
    change: files => {
      storage(files).buckets.sets.perSecond = 'setRate'
    },
    file: 'capabilities/storage.json',
    path: 'buckets.sets.perSecond',
    message: '"setRate" isn\'t a limit of this spec or core.json',
  },
  {
    name: "a call's permission that isn't there",
    change: files => {
      notes(files).calls['notes.list'].permission = 'notes-write'
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.list"].permission',
    message: '"notes-write" isn\'t a permission of this spec',
  },
  {
    name: "an arg's target that isn't there",
    change: files => {
      slack(files).calls['slack.history'].args.channel.target = 'slack-write'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.channel.target',
    message: '"slack-write" isn\'t a permission of this spec',
  },
  {
    name: "an example's grant that isn't there",
    change: files => {
      slack(files).examples[4].grants = ['slack-write']
    },
    file: 'capabilities/slack.json',
    path: 'examples[4].grants[0]',
    message: '"slack-write" isn\'t a permission of this spec',
  },
  {
    name: "a target's refusal that isn't there",
    change: files => {
      slack(files).permissions['slack-read'].target.refusal = 'channel-not-picked'
    },
    file: 'capabilities/slack.json',
    path: 'permissions["slack-read"].target.refusal',
    message: '"channel-not-picked" isn\'t a refusal of this spec or core.json',
  },
  {
    name: "an example's sample that isn't there",
    change: files => {
      slack(files).examples[0].sample = 'demos'
    },
    file: 'capabilities/slack.json',
    path: 'examples[0].sample',
    message: '"demos" isn\'t a sample of this spec',
  },
  {
    name: "an example's call that isn't there",
    change: files => {
      storage(files).examples[0].call = 'storage.got'
    },
    file: 'capabilities/storage.json',
    path: 'examples[0].call',
    message:
      '"storage.got" isn\'t a call of this spec, and only an unknown-call example can name one',
  },
  {
    name: "an example's refusal that isn't there",
    change: files => {
      storage(files).examples[5].refused = 'bad-inputs'
    },
    file: 'capabilities/storage.json',
    path: 'examples[5].refused',
    message: '"bad-inputs" isn\'t a refusal of this spec or core.json',
  },
  {
    name: 'an unknown-call example naming a call a spec defines',
    change: files => {
      storage(files).examples[6].call = 'slack.user'
    },
    file: 'capabilities/storage.json',
    path: 'examples[6].call',
    message: '"slack.user" is a call a spec defines',
  },

  // A pattern outside the grammar.
  ...badPatterns.map(
    ([what, pattern, problem]): BadCase => ({
      name: `a pattern with ${what}`,
      change: files => {
        slack(files).formats.user = pattern
      },
      file: 'capabilities/slack.json',
      path: 'formats.user',
      message: `isn't in the safe grammar: ${problem}`,
    }),
  ),
  {
    name: "a pattern count naming a limit that isn't a range",
    change: files => {
      storage(files).formats.key = '[a-z0-9._-]{setBurst}'
    },
    file: 'capabilities/storage.json',
    path: 'formats.key',
    message: "isn't in the safe grammar: {setBurst} doesn't name a range limit",
  },

  // An em dash in any text.
  {
    name: "an em dash in a spec's doc",
    change: files => {
      notes(files).doc[0] = `Notes ${emDash} and jobs`
    },
    file: 'capabilities/notes.json',
    path: 'doc[0]',
    message: 'holds an em dash, which no text here uses',
  },
  {
    name: "an em dash in a call's doc",
    change: files => {
      notes(files).calls['notes.list'].doc[0] = `The notes ${emDash} newest first.`
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.list"].doc[0]',
    message: 'holds an em dash, which no text here uses',
  },
  {
    name: "an em dash in a type's doc",
    change: files => {
      slack(files).types.SlackPage.doc[1] = `the first read ${emDash} and pending.`
    },
    file: 'capabilities/slack.json',
    path: 'types.SlackPage.doc[1]',
    message: 'holds an em dash, which no text here uses',
  },
  {
    name: "an em dash in a limit's doc",
    change: files => {
      notes(files).limits.noteRows.doc[0] = `The most rows ${emDash} notes.list gives.`
    },
    file: 'capabilities/notes.json',
    path: 'limits.noteRows.doc[0]',
    message: 'holds an em dash, which no text here uses',
  },
  {
    name: "an em dash in a capability's title",
    change: files => {
      slack(files).title = `Slack ${emDash} public channels`
    },
    file: 'capabilities/slack.json',
    path: 'title',
    message: 'holds an em dash, which no text here uses',
  },
  {
    name: 'an empty capability title',
    change: files => {
      slack(files).title = ''
    },
    file: 'capabilities/slack.json',
    path: 'title',
    message: "needs to be a string that isn't empty",
  },
  {
    name: "an em dash in a permission's title",
    change: files => {
      slack(files).permissions['slack-read'].title = `Read messages ${emDash} public ones`
    },
    file: 'capabilities/slack.json',
    path: 'permissions["slack-read"].title',
    message: 'holds an em dash, which no text here uses',
  },
  {
    name: "an em dash in a refusal's message",
    change: files => {
      core(files).refusals['call-failed'].message = `Bifrost couldn't finish ${emDash} try again.`
    },
    file: 'core.json',
    path: 'refusals["call-failed"].message',
    message: 'holds an em dash, which no text here uses',
  },

  // Doc text goes into a `/** */` comment, which these would end or turn into a tag.
  {
    name: 'a doc that would end its comment',
    change: files => {
      notes(files).calls['notes.write'].doc = ['Saves notes/*/text.']
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"].doc',
    message: "can't have */ in it, or a word that starts with @, as it goes in a doc comment",
  },
  {
    name: 'a doc with a tag',
    change: files => {
      slack(files).types.SlackPage.doc = ['The messages.', '@internal and pending.']
    },
    file: 'capabilities/slack.json',
    path: 'types.SlackPage.doc',
    message: "can't have */ in it, or a word that starts with @, as it goes in a doc comment",
  },

  // A call with no doc, or with no example that answers or none that's refused.
  {
    name: 'a call with no doc',
    change: files => {
      delete notes(files).calls['notes.write'].doc
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"]',
    message: 'a call needs "doc"',
  },
  {
    name: 'a call whose doc has no lines',
    change: files => {
      notes(files).calls['notes.write'].doc = []
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"].doc',
    message: 'needs to be a list of lines with some text in it',
  },
  {
    name: "a limit doc that isn't a list",
    change: files => {
      notes(files).limits.noteRows.doc = 'The most rows notes.list gives.'
    },
    file: 'capabilities/notes.json',
    path: 'limits.noteRows.doc',
    message: 'needs to be a list of lines with some text in it',
  },
  {
    name: 'a limit doc with no text',
    change: files => {
      notes(files).limits.noteRows.doc = ['  ']
    },
    file: 'capabilities/notes.json',
    path: 'limits.noteRows.doc',
    message: 'needs to be a list of lines with some text in it',
  },
  {
    name: 'a call with no example that answers',
    change: files => {
      const examples: { call: string }[] = notes(files).examples
      notes(files).examples = examples.filter(
        example => example.call !== 'notes.write' || !('answer' in example),
      )
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"]',
    message: 'a call needs an example that answers',
  },
  {
    name: "a call with no example that's refused",
    change: files => {
      const examples: { call: string }[] = notes(files).examples
      notes(files).examples = examples.filter(
        example => example.call !== 'notes.write' || !('refused' in example),
      )
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"]',
    message: "a call needs an example that's refused",
  },

  // core.json's lists.
  {
    name: "core.json naming a spec that isn't there",
    change: files => {
      core(files).capabilities.push('links')
    },
    file: 'core.json',
    path: 'capabilities[4]',
    message: "there's no capabilities/links.json",
  },
  {
    name: 'a refusalOrder code no spec defines',
    change: files => {
      core(files).refusalOrder.push('job-failed')
    },
    file: 'core.json',
    path: 'refusalOrder[11]',
    message: '"job-failed" isn\'t a refusal core.json or a spec defines',
  },
  {
    name: 'a refusalOrder code listed twice',
    change: files => {
      core(files).refusalOrder.push('bad-input')
    },
    file: 'core.json',
    path: 'refusalOrder[11]',
    message: '"bad-input" is listed twice',
  },
  {
    name: 'a refusalOrder code the host gives',
    change: files => {
      core(files).refusalOrder.push('bad-call')
    },
    file: 'core.json',
    path: 'refusalOrder[11]',
    message: '"bad-call" is the host\'s, and Heimdall never gives it',
  },

  // A spec's raw text, which holds only ASCII.
  {
    name: "a character outside ASCII in a spec's raw text",
    change: () => {},
    raw: files => ({
      'capabilities/storage.json': JSON.stringify(storage(files), null, 2),
    }),
    file: 'capabilities/storage.json',
    path: '',
    message: rawProblem(JSON.stringify(goodFiles()['capabilities/storage.json'], null, 2)),
  },

  // wire.lock.json holds the revisions and when each item came, so a spec that still says either
  // is told where they went, as is core.json, whether or not the object ever took the key, as a
  // permission never took since and core.json's limits never did either.
  {
    name: 'a version in a spec',
    change: files => {
      slack(files).version = 1
    },
    file: 'capabilities/slack.json',
    path: 'version',
    message: "isn't a key a spec takes; the generator keeps the revision in wire.lock.json",
  },
  {
    name: 'a version in core.json',
    change: files => {
      core(files).version = 1
    },
    file: 'core.json',
    path: 'version',
    message: "isn't a key core.json takes; the generator keeps the revision in wire.lock.json",
  },
  {
    name: 'since on a call',
    change: files => {
      notes(files).calls['notes.list'].since = 2
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.list"].since',
    message: `isn't a key a call takes; ${sinceHeld}`,
  },
  {
    name: 'since on an arg',
    change: files => {
      notes(files).calls['notes.list'].args.limit.since = 2
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.list"].args.limit.since',
    message: `isn't a key an int form takes; ${sinceHeld}`,
  },
  {
    name: 'since on a field',
    change: files => {
      notes(files).types.Note.fields.tags.since = 2
    },
    file: 'capabilities/notes.json',
    path: 'types.Note.fields.tags.since',
    message: `isn't a key a type form takes; ${sinceHeld}`,
  },
  {
    name: 'since on a limit',
    change: files => {
      notes(files).limits.noteList.since = 2
    },
    file: 'capabilities/notes.json',
    path: 'limits.noteList.since',
    message: `isn't a key a range limit takes; ${sinceHeld}`,
  },
  {
    name: 'since on a refusal',
    change: files => {
      notes(files).refusals['note-locked'].since = 2
    },
    file: 'capabilities/notes.json',
    path: 'refusals["note-locked"].since',
    message: `isn't a key a refusal takes; ${sinceHeld}`,
  },
  {
    name: 'since in core.json',
    change: files => {
      core(files).limits.callBurst.since = 2
    },
    file: 'core.json',
    path: 'limits.callBurst.since',
    message: `isn't a key a value limit takes; ${sinceHeld}`,
  },
  {
    name: 'since on a permission, which never took it',
    change: files => {
      notes(files).permissions['notes-read'].since = 2
    },
    file: 'capabilities/notes.json',
    path: 'permissions["notes-read"].since',
    message: `isn't a key a permission takes; ${sinceHeld}`,
  },

  // A long string in an example.
  {
    name: 'a $repeat of no times',
    change: files => {
      storage(files).examples[4].args.key.times = 0
    },
    file: 'capabilities/storage.json',
    path: 'examples[4].args.key.times',
    message: 'needs to be a whole number from 1 to 100000',
  },
  {
    name: 'a $repeat of too many times',
    change: files => {
      storage(files).examples[4].args.key.times = 100_001
    },
    file: 'capabilities/storage.json',
    path: 'examples[4].args.key.times',
    message: 'needs to be a whole number from 1 to 100000',
  },
  {
    name: "a $repeat as an example's args",
    change: files => {
      storage(files).examples[4].args = { $repeat: 'k', times: 2 }
    },
    file: 'capabilities/storage.json',
    path: 'examples[4].args',
    message: 'needs to be an object',
  },

  // The rest of what a spec can get wrong.
  {
    name: "a spec whose capability isn't its file's name",
    change: files => {
      notes(files).capability = 'note'
    },
    file: 'capabilities/notes.json',
    path: 'capability',
    message: 'needs to be "notes", the spec\'s file name',
  },
  {
    name: "a day that isn't one",
    change: files => {
      slack(files).refusals['channel-not-chosen'].approved = '2026-02-30'
    },
    file: 'capabilities/slack.json',
    path: 'refusals["channel-not-chosen"].approved',
    message: 'needs to be a day written as yyyy-mm-dd',
  },
  {
    name: "a permission approved on a day that isn't one",
    change: files => {
      slack(files).permissions['slack-read'].approved = '2026-02-30'
    },
    file: 'capabilities/slack.json',
    path: 'permissions["slack-read"].approved',
    message: 'needs to be a day written as yyyy-mm-dd',
  },
  {
    name: 'a call with no permission in a spec with two',
    change: files => {
      delete notes(files).calls['notes.list'].permission
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.list"]',
    message: 'a call needs "permission" in a spec with more than one',
  },
  {
    name: 'a call other than storage.get skipping the secret filter',
    change: files => {
      slack(files).calls['slack.user'].filterAnswer = false
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.user"].filterAnswer',
    message: 'only storage.get can skip the secret filter',
  },
  {
    name: "an int default outside the arg's range",
    change: files => {
      slack(files).calls['slack.history'].args.limit.default = 51
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.limit.default',
    message: "needs to be in the arg's range, 1 to 50",
  },
  {
    name: "an enum default that isn't one of its values",
    change: files => {
      notes(files).calls['notes.tidy'].args.state.default = 'drafted'
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.tidy"].args.state.default',
    message: 'needs to be a value of the enum',
  },
  {
    name: "an arg that isn't its target's format",
    change: files => {
      slack(files).calls['slack.history'].args.channel = { type: 'string', target: 'slack-read' }
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.channel',
    message: 'an arg with "slack-read" as its target needs to be its format, "channel"',
  },
  {
    name: 'a oneOf of types with the same keys',
    change: files => {
      notes(files).types.NoteJSON.fields = { text: 'json' }
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.tidy"].answer.oneOf[1]',
    message: 'has the same keys as "NoteText"',
  },
  {
    name: "a list unique on a field its type doesn't have",
    change: files => {
      slack(files).calls['slack.channels'].sample.shape.unique = 'key'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.channels"].sample.shape.unique',
    message: '"key" isn\'t a field of the list\'s type',
  },
  {
    name: "a form that's two forms at once",
    change: files => {
      slack(files).types.SlackPage.fields.pending = { int: [0, 1], kept: 4 }
    },
    file: 'capabilities/slack.json',
    path: 'types.SlackPage.fields.pending',
    message: 'a form can\'t be "int" and "kept" at once',
  },
  {
    name: 'null anywhere but an answer',
    change: files => {
      slack(files).types.SlackUser.fields.name = 'null'
    },
    file: 'capabilities/slack.json',
    path: 'types.SlackUser.fields.name',
    message: '"null" isn\'t a primitive or a format, enum or type of this spec',
  },
  {
    name: 'a sample value for a call with no sample',
    change: files => {
      notes(files).samples.demo['notes.read'] = []
    },
    file: 'capabilities/notes.json',
    path: 'samples.demo["notes.read"]',
    message: 'isn\'t a call of this spec with a sample, or the "at" of one',
  },
  {
    name: 'an example that answers and is refused',
    change: files => {
      slack(files).examples[1].answer = null
    },
    file: 'capabilities/slack.json',
    path: 'examples[1]',
    message: 'an example needs exactly one of "answer" or "refused"',
  },

  // A hidden or bidi character, which a \u escape could slip past the raw text's ASCII rule.
  {
    name: 'a bidi control in a doc',
    change: files => {
      notes(files).calls['notes.list'].doc[0] = `The notes, ${rlo}newest first.`
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.list"].doc[0]',
    message: 'holds U+202E, a hidden or bidi character, which no text here can hold',
  },
  {
    name: "a hidden character in a permission's title",
    change: files => {
      slack(files).permissions['slack-read'].title = `Read${zeroWidth} messages`
    },
    file: 'capabilities/slack.json',
    path: 'permissions["slack-read"].title',
    message: 'holds U+200B, a hidden or bidi character, which no text here can hold',
  },
  {
    name: 'a bidi control in a key',
    change: files => {
      storage(files)[`col${rlo}our`] = 'red'
    },
    file: 'capabilities/storage.json',
    path: '["col\\u202Eour"]',
    message: "isn't a key a spec takes",
    more: [
      {
        file: 'capabilities/storage.json',
        path: '["col\\u202Eour"]',
        message: 'its name holds U+202E, a hidden or bidi character, which no text here can hold',
      },
    ],
  },

  // A call that needs no permission says so.
  {
    name: 'a call with no permission in a spec with none',
    change: files => {
      delete storage(files).calls['storage.get'].permission
    },
    file: 'capabilities/storage.json',
    path: 'calls["storage.get"]',
    message: 'a call needs "permission": null in a spec with no permissions',
  },

  // A list an arg takes has a limit of its own, and a $repeat has a size.
  // Only a fit cuts what a call answers, so without one a most is a cap nobody keeps.
  {
    name: "an answer's list with a most and no fit",
    change: files => {
      delete notes(files).calls['notes.list'].fit
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.list"].answer.most',
    message:
      "nothing cuts notes.list's answer to it, so put it in the sample's shape, or give the call " +
      'a fit that cuts the list',
  },
  {
    name: 'a most on a list inside what a call with no fit answers',
    change: files => {
      notes(files).types.NoteText.fields.tags = { list: 'string', most: 5 }
      notes(files).types.NoteText.sample = { tags: [] }
    },
    file: 'capabilities/notes.json',
    path: 'types.NoteText.fields.tags.most',
    message:
      "nothing cuts notes.tidy's answer to it, so put it in the sample's shape, or give the call " +
      'a fit that cuts the list',
  },
  {
    name: 'a list arg with no most',
    change: files => {
      delete notes(files).calls['notes.write'].args.cards.most
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"].args.cards',
    message: 'a list an arg takes needs "most"',
  },
  {
    name: 'a $repeat that makes too many units',
    change: files => {
      storage(files).examples[4].args.key = { $repeat: 'kk', times: 50_001 }
    },
    file: 'capabilities/storage.json',
    path: 'examples[4].args.key',
    message: 'a $repeat can make at most 100000 UTF-16 units',
  },

  // A key that comes twice in one object, which JSON.parse would quietly take the last of.
  {
    name: 'a key twice in one object',
    change: () => {},
    raw: files => ({
      'capabilities/storage.json': ascii(JSON.stringify(storage(files), null, 2)).replace(
        '"formats": {',
        '"formats": {\n    "key": "[a-z]{storageKey}",',
      ),
    }),
    file: 'capabilities/storage.json',
    path: 'formats.key',
    message: 'is in its object twice, and JSON.parse would keep only the last',
  },
  {
    name: "a key twice in an example's args",
    change: () => {},
    raw: files => ({
      'capabilities/storage.json': ascii(JSON.stringify(storage(files), null, 2)).replace(
        '"value": "light"',
        '"value": "light", "key": "theme"',
      ),
    }),
    file: 'capabilities/storage.json',
    path: 'examples[2].args.key',
    message: 'is in its object twice, and JSON.parse would keep only the last',
  },

  // Sample values and examples have the shapes their forms give.
  {
    name: 'a sample value of the wrong shape',
    change: files => {
      slack(files).samples.demo['slack.user'].U0123ABCD = 123
    },
    file: 'capabilities/slack.json',
    path: 'samples.demo["slack.user"].U0123ABCD',
    message: 'needs to be a string',
  },
  {
    name: 'a sample value with a key outside its format',
    change: files => {
      storage(files).samples.saved.storage = { Theme: 'dark' }
    },
    file: 'capabilities/storage.json',
    path: 'samples.saved.storage.Theme',
    message: 'isn\'t a key of the form "key"',
  },
  {
    name: "an example answer Bifrost couldn't give",
    change: files => {
      slack(files).examples[5].answer[0].name = ' team-chat'
    },
    file: 'capabilities/slack.json',
    path: 'examples[5].answer[0].name',
    message: 'needs to be trimmed already, and not empty',
  },
  {
    name: "an example answer with a field its type doesn't have",
    change: files => {
      slack(files).examples[8].answer.team = 'T0123ABCD'
    },
    file: 'capabilities/slack.json',
    path: 'examples[8].answer.team',
    message: "isn't a field of SlackUser",
  },
  {
    name: 'an answering example whose args are wrong',
    change: files => {
      storage(files).examples[2].args.key = 'Theme'
    },
    file: 'capabilities/storage.json',
    path: 'examples[2].args.key',
    message: 'needs to be a string of the format "key"',
  },
  {
    name: 'an answering example with an arg left out',
    change: files => {
      notes(files).examples[3].args = {}
    },
    file: 'capabilities/notes.json',
    path: 'examples[3].args',
    message: 'needs "title", as the call has no default for it',
  },
  {
    name: "an answering example with an arg the call doesn't take",
    change: files => {
      notes(files).examples[3].args.colour = 'red'
    },
    file: 'capabilities/notes.json',
    path: 'examples[3].args.colour',
    message: "isn't an arg of the call",
  },
  {
    name: "a target's refusal example whose args are wrong",
    change: files => {
      slack(files).examples[2].args.channel = 'D0999ZZZZ'
    },
    file: 'capabilities/slack.json',
    path: 'examples[2].args.channel',
    message: 'needs to be a string of the format "channel"',
  },
  // A call's client signature: name(arg, arg, { arg, arg }), naming every arg once (R34).
  {
    name: "a client that isn't a name and its args",
    change: files => {
      slack(files).calls['slack.channels'].client = 'channels'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.channels"].client',
    message: 'needs to be a name and its args, such as history(channel, { limit })',
  },
  {
    name: 'a client that names an arg twice',
    change: files => {
      slack(files).calls['slack.thread'].client = 'thread(channel, channel)'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.thread"].client',
    message: 'names "channel" twice',
    more: [
      {
        file: 'capabilities/slack.json',
        path: 'calls["slack.thread"].client',
        message: 'leaves out the arg "ts"',
      },
    ],
  },
  {
    name: "a client that names an arg the call doesn't have",
    change: files => {
      slack(files).calls['slack.user'].client = 'user(id, team)'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.user"].client',
    message: '"team" isn\'t an arg of the call',
  },
  {
    name: 'a needed arg after one that can be left out',
    change: files => {
      notes(files).calls['notes.write'].client = 'write(body, title, { cards, parent, topic })'
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"].client',
    message: '"title" is needed, so it can\'t come after "body", which can be left out',
  },
  {
    name: 'a { } group with no comma before it',
    change: files => {
      slack(files).calls['slack.history'].client = 'history(channel { limit })'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].client',
    message: 'its { } group needs a comma before it',
  },
  {
    name: 'two calls with one client name',
    change: files => {
      slack(files).calls['slack.thread'].client = 'history(channel, ts)'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.thread"].client',
    message: '"history" is already the client name of "slack.history"',
  },

  // What the emitters rely on.
  {
    name: "an arg that's optional and nullable at once",
    change: files => {
      notes(files).calls['notes.write'].args.parent = { nullable: 'noteId', optional: true }
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"].args.parent',
    message: 'an arg can\'t be optional and nullable at once, so give it "default": null',
  },
  // Each call's path on bifrost, its spec's sdk and its client name, names it in the catalogue.
  {
    name: 'an sdk deeper than one name under bifrost',
    change: files => {
      storage(files).sdk = 'bifrost.my.storage'
    },
    file: 'capabilities/storage.json',
    path: 'sdk',
    message: 'needs to be bifrost, or bifrost and one more name, such as bifrost.slack',
  },
  {
    name: 'two specs with one sdk',
    change: files => {
      files['capabilities/board.json'].sdk = 'bifrost.slack'
    },
    file: 'capabilities/board.json',
    path: 'sdk',
    message: '"bifrost.slack" is already a path on bifrost in capabilities/slack.json',
  },
  {
    name: "a call on the path of another spec's sdk",
    change: files => {
      files['capabilities/board.json'].calls['board.size'].client = 'notes()'
    },
    file: 'capabilities/board.json',
    path: 'calls["board.size"].client',
    message: '"bifrost.notes" is already a path on bifrost in capabilities/notes.json',
  },
  {
    name: "a oneOf anywhere but a call's whole answer",
    change: files => {
      slack(files).types.SlackPage.fields.pending = { oneOf: ['SlackUser', 'SlackChannel'] }
    },
    file: 'capabilities/slack.json',
    path: 'types.SlackPage.fields.pending',
    message: "a oneOf can only be a call's whole answer",
  },
  {
    name: "a default its arg's form refuses",
    change: files => {
      notes(files).calls['notes.write'].args.body.default = `body${zeroWidth}`
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"].args.body.default',
    message: "holds U+200B, which this text can't hold",
  },
  {
    name: 'an example answer of the wrong whole number',
    change: files => {
      slack(files).examples[0].answer.messages[0].replies = 1.5
    },
    file: 'capabilities/slack.json',
    path: 'examples[0].answer.messages[0].replies',
    message: 'needs to be a whole number from 0 to 1000000',
  },
  {
    name: 'an arg with a name the generated code uses',
    change: files => {
      notes(files).calls['notes.write'].client =
        'write(title, body, { cards, parent, topic, module })'
      notes(files).calls['notes.write'].args.module = { type: 'string', optional: true }
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"].args.module',
    message:
      'an arg can\'t be called "module", as the code generated for the call uses that ' +
      'name itself',
  },
  {
    name: 'an arg with a name every JavaScript object has',
    change: files => {
      notes(files).calls['notes.write'].client =
        'write(title, body, { cards, parent, topic, valueOf })'
      notes(files).calls['notes.write'].args.valueOf = { type: 'json', optional: true }
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"].args.valueOf',
    message:
      'an arg can\'t be called "valueOf", as every JavaScript object has it, so the ' +
      'framework would take a call that leaves it out as sending it',
  },
  {
    name: 'a field with a name the generated code uses',
    change: files => {
      slack(files).types.SlackUser.fields.wire = 'string'
    },
    file: 'capabilities/slack.json',
    path: 'types.SlackUser.fields.wire',
    message:
      'a field can\'t be called "wire", as the code generated for its type uses that ' +
      'name itself',
  },
  {
    name: 'two args with a target',
    change: files => {
      const history = slack(files).calls['slack.history']
      history.client = 'history(channel, { limit, also })'
      history.args.also = { format: 'channel', target: 'slack-read', optional: true }
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args',
    message: 'only one arg of a call can have a target',
    more: [optionalTarget('also')],
  },
  {
    name: 'an arg with a target that can be left out',
    change: files => {
      const history = slack(files).calls['slack.history']
      history.client = 'history({ channel, limit })'
      history.args.channel.optional = true
    },
    ...optionalTarget('channel'),
  },
  {
    name: "an arg of its permission's target format with no target",
    change: files => {
      delete slack(files).calls['slack.history'].args.channel.target
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.channel',
    message: untargeted,
  },
  {
    name: "a bare arg of its permission's target format, which can't say a target",
    change: files => {
      slack(files).calls['slack.thread'].args.channel = 'channel'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.thread"].args.channel',
    message: untargeted,
  },
  {
    name: 'the target format in a type, inside a nullable list an arg takes',
    change: files => {
      const spec = slack(files)
      spec.types.SlackPlace = { fields: { at: { nullable: 'channel' } } }
      const { args } = spec.calls['slack.user']
      args.places = { nullable: { list: 'SlackPlace', most: 3 }, default: null }
      spec.calls['slack.user'].client = 'user(id, { places })'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.user"].args.places',
    message: heldInside,
  },
  {
    name: "the target format in a map's key",
    change: files => {
      const spec = slack(files)
      spec.calls['slack.user'].args.read = {
        map: { key: 'channel/ts', value: 'bool' },
        optional: true,
      }
      spec.calls['slack.user'].client = 'user(id, { read })'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.user"].args.read',
    message: heldInside,
  },
  {
    name: 'the target format in a new call that needs no permission',
    change: files => peek(files, { permission: null }),
    file: 'capabilities/slack.json',
    path: 'calls["slack.peek"].args.channel',
    message: unneeded,
  },
  {
    name: 'the target format inside a list, in a new call that needs no permission',
    change: files => {
      const args = { channels: { list: 'channel', most: 3 } }
      peek(files, { permission: null, client: 'peek(channels)', args })
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.peek"].args.channels',
    message: unneededInside,
  },
  {
    name: 'the target format in a new call whose new permission has no target',
    change: files => {
      needSlackRead(files)
      slack(files).permissions['slack-names'] = readNames
      peek(files, { permission: 'slack-names' })
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.peek"].args.channel',
    message: unneeded,
  },
  {
    name: "the target format in a new call whose own permission's target is another format",
    change: files => {
      needSlackRead(files)
      const { permissions } = slack(files)
      const target = { ...permissions['slack-read'].target, format: 'user' }
      permissions['slack-people'] = { ...readNames, target }
      // slack.user takes a user by its id, so it needs the permission that targets one and says so.
      const user = slack(files).calls['slack.user']
      user.permission = 'slack-people'
      user.args.id = { format: 'user', target: 'slack-people' }
      peek(files, { permission: 'slack-people' })
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.peek"].args.channel',
    message: unneeded,
  },
  {
    name: 'a target in a new call that needs no permission',
    change: files => {
      peek(files, { permission: null, args: { channel: checkedChannel } })
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.peek"].args.channel.target',
    message: unneededTarget,
  },
  {
    name: 'a target in a new call that needs another permission, with no target',
    change: files => {
      needSlackRead(files)
      slack(files).permissions['slack-names'] = readNames
      peek(files, { permission: 'slack-names', args: { channel: checkedChannel } })
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.peek"].args.channel.target',
    message: unneededTarget,
  },
  {
    // Nothing else is wrong with it, as only a call that needs a permission needs its format.
    name: "a target the call doesn't need that has no format",
    change: files => {
      needSlackRead(files)
      const { format: _, ...target } = slack(files).permissions['slack-read'].target
      slack(files).permissions['slack-all'] = { ...readNames, target }
      slack(files).calls['slack.user'].args.id = { format: 'user', target: 'slack-all' }
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.user"].args.id.target',
    message: 'needs to be the permission the call needs',
  },
  {
    name: 'a null target with no reason, in a call that needs no permission',
    change: files => {
      const args = { channel: { format: 'channel', target: null } }
      peek(files, { permission: null, args })
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.peek"].args.channel',
    message: '"target": null needs a "whyNoTarget" beside it, saying why the call is safe without',
  },
  {
    name: 'a second format with the pattern of one a permission targets',
    change: files => {
      const { formats } = slack(files)
      formats.place = formats.channel
      peek(files, { permission: null, args: { channel: 'place' } })
    },
    file: 'capabilities/slack.json',
    path: 'formats.place',
    message: 'has the pattern of "channel", which "slack-read" targets, so use that one',
  },
  {
    name: "a format with the pattern of one another spec's permission targets",
    change: files => {
      notes(files).formats.place = slack(files).formats.channel
      notes(files).calls['notes.write'].args.at = { format: 'place', optional: true }
      notes(files).calls['notes.write'].client = 'write(title, body, { cards, parent, topic, at })'
    },
    file: 'capabilities/notes.json',
    path: 'formats.place',
    message:
      'has the pattern of "channel" in slack.json, which "slack-read" targets there and nothing ' +
      'checks here, so take it in a call of that spec',
  },
  {
    name: 'a null target with no reason',
    change: files => {
      slack(files).calls['slack.history'].args.channel.target = null
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.channel',
    message: '"target": null needs a "whyNoTarget" beside it, saying why the call is safe without',
  },
  {
    name: 'a null target with an empty reason',
    change: files => {
      const { channel } = slack(files).calls['slack.history'].args
      channel.target = null
      channel.whyNoTarget = ' '
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.channel.whyNoTarget',
    message: 'needs to say why the call is safe without the target',
  },
  {
    name: 'a reason beside a target',
    change: files => {
      slack(files).calls['slack.history'].args.channel.whyNoTarget = 'It reads nothing.'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.channel.whyNoTarget',
    message: 'only goes beside "target": null',
  },
  {
    name: 'a null target on an arg with none to skip',
    change: files => {
      const { args } = slack(files).calls['slack.user']
      args.id = { format: 'user', target: null, whyNoTarget: 'A user is no channel.' }
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.user"].args.id.target',
    message: 'can only be null for an arg that holds a format a permission of this spec targets',
  },
  {
    name: "a target on a permission the call doesn't need, where its own has one",
    change: files => {
      const { permissions, calls } = slack(files)
      permissions['slack-write'] = {
        ...structuredClone(permissions['slack-read']),
        title: 'Post messages in the public Slack channels you choose',
      }
      for (const call of Object.values<Loose>(calls)) call.permission = 'slack-read'
      calls['slack.history'].args.channel.target = 'slack-write'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.channel.target',
    message:
      'is "slack-write", but the call needs "slack-read", whose choices are the ones to check',
  },
  {
    name: "a permission's null target",
    change: files => {
      slack(files).permissions['slack-read'].target = null
      delete slack(files).calls['slack.history'].args.channel.target
      delete slack(files).calls['slack.thread'].args.channel.target
    },
    file: 'capabilities/slack.json',
    path: 'permissions["slack-read"].target',
    message: 'a target needs to be an object',
  },
  {
    name: "a target with no format, on a call's permission",
    change: files => {
      delete slack(files).permissions['slack-read'].target.format
    },
    file: 'capabilities/slack.json',
    path: 'permissions["slack-read"].target',
    message: noFormat,
  },
  {
    name: 'kept text in a type an arg takes',
    change: files => {
      notes(files).types.NoteCard.fields.label = { kept: 40 }
    },
    file: 'capabilities/notes.json',
    path: 'types.NoteCard.fields.label',
    message: "kept text is cut to fit, so it can't be in what a module sends",
  },
  {
    name: 'kept text in an arg',
    change: files => {
      notes(files).calls['notes.write'].args.title = { kept: 80 }
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"].args.title',
    message: "kept text is cut to fit, so it can't be in what a module sends",
  },

  // The docs keys, which the docs show in their tables as they are.
  {
    name: 'a call with no table',
    change: files => {
      delete storage(files).calls['storage.get'].table
    },
    file: 'capabilities/storage.json',
    path: 'calls["storage.get"]',
    message: 'a call needs "table"',
  },
  {
    name: 'a table with no answer',
    change: files => {
      slack(files).calls['slack.user'].table = { args: '`id`' }
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.user"].table',
    message: 'a table needs "answer"',
  },
  {
    name: "a table cell that's an empty list",
    change: files => {
      slack(files).calls['slack.user'].table.answer = []
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.user"].table.answer',
    message: "needs to be a string that isn't empty, or a list of them",
  },
  {
    name: 'a bar in a table cell',
    change: files => {
      slack(files).calls['slack.user'].table.args = ['`id`', '| more']
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.user"].table.args',
    message: "holds a |, which would end its cell in the docs' table",
  },
  {
    name: 'a bar in a message the docs show',
    change: files => {
      storage(files).refusals['storage-full'].message = 'Full | stop.'
    },
    file: 'capabilities/storage.json',
    path: 'refusals["storage-full"].message',
    message: "holds a |, which would end its cell in the docs' table",
  },
  {
    name: "a character outside ASCII in a refusal's table text",
    change: files => {
      core(files).refusals['not-available-yet'].table = `Not yet${String.fromCodePoint(0x2026)}`
    },
    file: 'core.json',
    path: 'refusals["not-available-yet"].table',
    message: 'holds U+2026, where the docs need plain ASCII',
  },
  {
    name: 'a character outside ASCII in a message the docs show',
    change: files => {
      core(files).refusals['module-off'].message =
        `This module has been turned off${String.fromCodePoint(0x2026)}`
    },
    file: 'core.json',
    path: 'refusals["module-off"].message',
    message: 'holds U+2026, where the docs need plain ASCII, so give the refusal a "table" text',
  },
  {
    name: "an Args cell naming an arg the call doesn't have",
    change: files => {
      storage(files).calls['storage.set'].table.args = '`key`, `value` (`null` removes), `ttl`'
    },
    file: 'capabilities/storage.json',
    path: 'calls["storage.set"].table.args',
    message: "names `ttl`, which isn't an arg of this call",
  },
  {
    name: 'an Args cell leaving out an arg the call has',
    change: files => {
      storage(files).calls['storage.set'].table.args = ['`key`, and a value', '(`null` removes)']
    },
    file: 'capabilities/storage.json',
    path: 'calls["storage.set"].table.args',
    message: 'leaves out `value`, an arg of this call',
  },
  {
    name: "a cap that isn't a pair",
    change: files => {
      notes(files).caps[0] = ['Note writes per module']
    },
    file: 'capabilities/notes.json',
    path: 'caps[0]',
    message: 'needs to be a cap and its value, as [cap, value]',
  },
  {
    name: "a cap naming a limit that isn't there",
    change: files => {
      notes(files).caps[1][1] = '{noteLists} notes'
    },
    file: 'capabilities/notes.json',
    path: 'caps[1][1]',
    message: '"{noteLists}" isn\'t a limit of this spec or core.json',
  },
  {
    name: "a cap in core.json naming a spec's limit",
    change: files => {
      core(files).caps[0][1] = 'A bucket of {setBurst}'
    },
    file: 'core.json',
    path: 'caps[0][1]',
    message: '"{setBurst}" isn\'t a limit of this spec or core.json',
  },
  {
    name: "a brace in a cap that isn't around a limit",
    change: files => {
      notes(files).caps[1][1] = ['{noteList} notes {', 'or so']
    },
    file: 'capabilities/notes.json',
    path: 'caps[1][1]',
    message: 'can only hold { and } around the name of a limit',
  },
  {
    name: 'a cap two specs give',
    change: files => {
      storage(files).caps.push(['A notes list', 'Some'])
    },
    file: 'capabilities/notes.json',
    path: 'caps[1][0]',
    message: '"A notes list" is already a cap in capabilities/storage.json',
  },
]

test('aGoodFixturePasses', () => {
  const { core, specs } = loadSpecs(good)
  assert.deepEqual(core.capabilities, ['storage', 'notes', 'slack', 'board'])
  assert.deepEqual(
    specs.map(spec => spec.capability),
    ['storage', 'notes', 'slack', 'board'],
  )
  // A section a spec leaves out loads as an empty one.
  assert.deepEqual(specs[0].permissions, {})
  assert.deepEqual(specs[0].enums, {})
  assert.deepEqual(specs[0].types, {})
  assert.equal(specs[2].calls['slack.history'].client, 'history(channel, { limit })')
})

test('anArgCanSkipItsTargetWithAReason', () => {
  const files = goodFiles()
  const { calls, types } = slack(files)
  const whyNoTarget = ['It only gives back what the module sent,', 'so nothing is read.']
  calls['slack.thread'].args.channel = { format: 'channel', target: null, whyNoTarget }
  types.SlackPlace = { fields: { at: 'channel' } }
  calls['slack.user'].args.place = {
    type: 'SlackPlace',
    optional: true,
    target: null,
    whyNoTarget: 'The name is the same in every channel.',
  }
  calls['slack.user'].client = 'user(id, { place })'
  assert.deepEqual(problems(write(files)), [])
  // So can an arg of a call that needs no permission, or one with no target.
  const open = goodFiles()
  needSlackRead(open)
  slack(open).permissions['slack-names'] = readNames
  slack(open).calls['slack.user'].permission = 'slack-names'
  const skipped = { target: null, whyNoTarget }
  slack(open).calls['slack.user'].args.at = { format: 'channel', optional: true, ...skipped }
  slack(open).calls['slack.user'].client = 'user(id, { at })'
  const channels = { list: 'channel', most: 3, ...skipped }
  peek(open, { permission: null, client: 'peek(channels)', args: { channels } })
  assert.deepEqual(problems(write(open)), [])
})

// Each message about a call that doesn't need the permission gives two ways round it, and the
// checker takes both of them.
describe('theWaysRoundAnUnneededTargetPass', () => {
  const channels = { list: 'channel', most: 3 }
  const skipped = { target: null, whyNoTarget: 'It reads nothing.' }
  const cases: [string, string, Loose, string][] = [
    ['an arg that says nothing', 'channel', { format: 'channel' }, unneeded],
    ['an arg that holds it inside', 'channels', channels, unneededInside],
    ['an arg that names it', 'channel', checkedChannel, unneededTarget],
  ]
  for (const permission of [null, 'slack-names']) {
    for (const [name, arg, form, message] of cases) {
      test(`${name}, in a call that needs ${permission ?? 'nothing'}`, () => {
        const said = (parts: Loose) => {
          const files = goodFiles()
          needSlackRead(files)
          slack(files).permissions['slack-names'] = readNames
          peek(files, parts)
          return problems(write(files)).map(problem => problem.message)
        }
        const client = `peek(${arg})`
        assert.deepEqual(said({ permission, client, args: { [arg]: form } }), [message])
        assert.deepEqual(said({ permission: 'slack-read', args: { channel: checkedChannel } }), [])
        const without = { [arg]: { ...form, ...skipped } }
        assert.deepEqual(said({ permission, client, args: without }), [])
      })
    }
  }
})

test('aDashOrHiddenCharacterInAValuePasses', () => {
  // A value a module sends or gets can hold anything, so only the spec's own text is held to
  // the rules.
  const files = goodFiles()
  slack(files).samples.demo['slack.history'].C0123ABCD[0].text = `Hello ${emDash} again`
  notes(files).calls['notes.write'].args.body.default = `${emDash}`
  storage(files).examples[3].args.value = `light ${rlo}`
  assert.deepEqual(problems(write(files)), [])
})

describe('eachBadSpecIsRefused', () => {
  test.each(badCases)('$name', bad => {
    const files = goodFiles()
    bad.change(files)
    const found = problems(write(files, bad.raw?.(files)))
      .map(problemLine)
      .sort()
    const wanted = [{ file: bad.file, path: bad.path, message: bad.message }, ...(bad.more ?? [])]
    assert.deepEqual(found, wanted.map(problemLine).sort())
  })
})

test('aSpecFileCoreJsonDoesntListIsRefused', () => {
  const root = write(goodFiles(), { 'capabilities/links.json': '{}\n' })
  assert.deepEqual(problems(root), [
    { file: 'capabilities/links.json', path: '', message: "core.json doesn't list it" },
  ])
})

test('aRepeatOutsideExamplesIsRefused', () => {
  const files = goodFiles()
  const repeat = { $repeat: 'Hello', times: 2 }
  slack(files).samples.demo['slack.history'].C0123ABCD[0].text = repeat
  notes(files).calls['notes.write'].args.body.default = repeat
  assert.deepEqual(problems(write(files)), [
    {
      file: 'capabilities/notes.json',
      path: 'calls["notes.write"].args.body.default',
      message: "a $repeat can only go in an example's args or answer",
    },
    {
      file: 'capabilities/slack.json',
      path: 'samples.demo["slack.history"].C0123ABCD[0].text',
      message: "a $repeat can only go in an example's args or answer",
    },
  ])
})

const limits = new Map([
  ['storageKey', [1, 64] as const],
  ['bigRange', [1, 5_000] as const],
  ['fromNone', [0, 8] as const],
])

test('theGrammarTakesTodaysPatterns', () => {
  const today = [
    'C[A-Z0-9]{8,12}',
    '[UW][A-Z0-9]{8,12}',
    'T[A-Z0-9]{8,12}',
    '[0-9]{10}\\.[0-9]{6}',
    '[a-z0-9._-]{storageKey}',
  ]
  for (const pattern of today) assert.ok(isSafePattern(pattern, limits), pattern)
  const code = (char: string) => char.charCodeAt(0)
  assert.deepEqual(parsePattern('[a-z0-9._-]{storageKey}', limits), {
    atoms: [
      {
        ranges: [
          [code('a'), code('z')],
          [code('0'), code('9')],
          [code('.'), code('.')],
          [code('_'), code('_')],
          [code('-'), code('-')],
        ],
        count: { limit: 'storageKey' },
      },
    ],
  })
  assert.deepEqual(parsePattern('[0-9]{10}\\.[0-9]{6}', limits), {
    atoms: [
      { ranges: [[code('0'), code('9')]], count: { min: 10, max: 10 } },
      { ranges: [[code('.'), code('.')]], count: { min: 1, max: 1 } },
      { ranges: [[code('0'), code('9')]], count: { min: 6, max: 6 } },
    ],
  })
})

test('theGrammarTakesPatternsWithOneWayToMatch', () => {
  const taken = [
    // A varying count followed by a character it can't take.
    '[a-z]{1,3}[0-9]',
    // A count that can be nothing, followed by one that has to take a character it can't.
    '[a-z]{1,3}[0-9]{1,2}[a-z]',
    'a{0,3}b',
    'a{1000}',
    // The escapes the u flag takes, and a dash escaped inside a class.
    '\\.\\(\\)\\[\\]\\{\\}\\|\\?\\*\\+\\^\\$\\\\',
    '[\\-a]',
    '[a\\]]',
    'a{fromNone}b',
  ]
  for (const pattern of taken) assert.deepEqual(problem(pattern), undefined, pattern)
})

// Why the grammar refuses a pattern, or undefined when it takes it.
function problem(pattern: string): string | undefined {
  const read = parsePattern(pattern, limits)
  return 'problem' in read ? read.problem : undefined
}

test('theGrammarRefusesAPatternWithTwoWaysToMatch', () => {
  const twoWays = (first: number, then: number) =>
    `atom ${first} repeats a varying number of ` +
    `times and atom ${then} after it can take the same character, so a match could stop in ` +
    'more than one place'
  assert.equal(problem('[a-z]{1,3}a'), twoWays(1, 2))
  assert.equal(problem('a{0,1}a'), twoWays(1, 2))
  // A count that can be nothing is looked past to the atom after it.
  assert.equal(problem('[a-z]{1,3}[0-9]{0,2}[a-z]'), twoWays(1, 3))
  assert.equal(problem('[a-z0-9._-]{storageKey}a'), twoWays(1, 2))
  assert.equal(problem('a{0,3}'), 'the pattern can match an empty string')
  assert.equal(problem('a{0,3}[0-9]{fromNone}'), 'the pattern can match an empty string')
  assert.equal(
    problem('a{1,1001}'),
    "{1,1001} isn't a count from a lowest to a highest of 1 to 1000",
  )
  assert.equal(problem('a{bigRange}'), '{bigRange} needs to reach a highest of 1 to 1000')
  for (const escaped of ['\\-', '\\<', '\\/', '\\!', '\\_']) {
    assert.equal(
      problem(`a${escaped}`),
      `"${escaped}" isn't taken, as only a regex's special characters can be escaped`,
    )
  }
  assert.equal(
    problem('[a\\_]'),
    '"\\_" isn\'t taken, as only a regex\'s special characters and "-" can be escaped',
  )
})

test('theGrammarRefusesEverythingElse', () => {
  const refused = [
    ...badPatterns.map(([, pattern]) => pattern),
    '',
    'a*',
    'a?',
    'a{2,}',
    'a{,2}',
    'a{0}',
    'a{3,2}',
    'a{2}{3}',
    '{2}',
    '[^a]',
    '[]',
    '[a-z',
    '[z-a]',
    '[a-c-e]',
    '[--z]',
    '[a&&b]',
    '[a[b]]',
    'a\\',
    '\\w',
    'a{setBurst}',
    `a${String.fromCodePoint(0x200b)}`,
  ]
  for (const pattern of refused) assert.ok(!isSafePattern(pattern, limits), pattern)
})

test('anErrorNamesTheFileAndThePath', () => {
  const files = goodFiles()
  slack(files).calls['slack.history'].args.limit.default = 'slackHistoryMost'
  const root = write(files)
  const message = '"slackHistoryMost" isn\'t a value limit of this spec or core.json'
  assert.throws(
    () => loadSpecs(root),
    (error: unknown) => {
      assert.ok(error instanceof SpecError)
      const path = 'calls["slack.history"].args.limit.default'
      assert.deepEqual(error.problems, [{ file: 'capabilities/slack.json', path, message }])
      assert.equal(error.message, `capabilities/slack.json: ${path}: ${message}`)
      return true
    },
  )
})
