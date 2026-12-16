// Tests the spec checker. The good fixture (a storage spec as Task 3 describes it, the design's
// slack.json with the examples it needs, and a notes spec for the forms those two don't use)
// passes, and each bad case changes one thing in a copy of it, written to a folder of its own, so
// a case can't pass on the back of another problem. Node runs this file as it is:
// node --test 'test/*.test.ts'
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { after, test } from 'node:test'

import { loadSpecs, problemLine, SpecError } from '../src/check.ts'
import type { Problem } from '../src/check.ts'
import { isSafePattern, parsePattern } from '../src/pattern.ts'

const good = join(import.meta.dirname, 'fixtures', 'good')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-'))
after(() => rmSync(scratch, { recursive: true, force: true }))

const emDash = String.fromCodePoint(0x2014)

// The fixture's files by path, parsed, for a case to change as it likes.
type Files = Record<string, any>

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
  text.replace(/[^\x00-\x7f]/g, char => `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`)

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

const core = (files: Files) => files['core.json']
const storage = (files: Files) => files['capabilities/storage.json']
const notes = (files: Files) => files['capabilities/notes.json']
const slack = (files: Files) => files['capabilities/slack.json']

interface BadCase {
  name: string
  change: (files: Files) => void
  raw?: (files: Files) => Record<string, string>
  file: string
  path: string
  message: RegExp
}

const unknownKeys: [string, string, (files: Files) => Record<string, unknown>][] = [
  ['core.json', 'colour', files => core(files)],
  ['core.json', 'refusals["bad-input"].colour', files => core(files).refusals['bad-input']],
  ['core.json', 'limits.callBurst.colour', files => core(files).limits.callBurst],
  ['core.json', 'buckets.calls.colour', files => core(files).buckets.calls],
  ['capabilities/storage.json', 'colour', files => storage(files)],
  ['capabilities/slack.json', 'permissions["slack-read"].colour',
    files => slack(files).permissions['slack-read']],
  ['capabilities/slack.json', 'permissions["slack-read"].target.colour',
    files => slack(files).permissions['slack-read'].target],
  ['capabilities/slack.json', 'limits.slackHistory.colour',
    files => slack(files).limits.slackHistory],
  ['capabilities/storage.json', 'buckets.sets.colour', files => storage(files).buckets.sets],
  ['capabilities/storage.json', 'refusals["storage-full"].colour',
    files => storage(files).refusals['storage-full']],
  ['capabilities/slack.json', 'types.SlackPage.colour', files => slack(files).types.SlackPage],
  ['capabilities/slack.json', 'types.SlackMessage.fields.text.colour',
    files => slack(files).types.SlackMessage.fields.text],
  ['capabilities/slack.json', 'calls["slack.history"].colour',
    files => slack(files).calls['slack.history']],
  ['capabilities/slack.json', 'calls["slack.history"].args.limit.colour',
    files => slack(files).calls['slack.history'].args.limit],
  ['capabilities/slack.json', 'calls["slack.history"].sample.colour',
    files => slack(files).calls['slack.history'].sample],
  ['capabilities/slack.json', 'calls["slack.history"].sample.shape.colour',
    files => slack(files).calls['slack.history'].sample.shape],
  ['capabilities/slack.json', 'calls["slack.history"].sample.shape.map.colour',
    files => slack(files).calls['slack.history'].sample.shape.map],
  ['capabilities/slack.json', 'calls["slack.history"].sample.shape.map.value.colour',
    files => slack(files).calls['slack.history'].sample.shape.map.value],
  ['capabilities/slack.json', 'examples[0].colour', files => slack(files).examples[0]],
  ['capabilities/storage.json', 'examples[4].args.key.colour',
    files => storage(files).examples[4].args.key],
]

// A pattern outside the grammar, put in slack's user format.
const badPatterns: [string, string][] = [
  ['a dot', '[UW].{8,12}'],
  ['a bar', 'U|W'],
  ['a \\d', '[UW]\\d{8,12}'],
  ['a plus', '[UW][A-Z0-9]+'],
  ['a group', '([UW])[A-Z0-9]{8,12}'],
  ['an anchor', '^[UW][A-Z0-9]{8,12}$'],
  ['a non-ASCII class', `[UW${String.fromCodePoint(0xc9)}][A-Z0-9]{8,12}`],
]

const badCases: BadCase[] = [
  ...unknownKeys.map(([file, path, at]): BadCase => ({
    name: `an unknown key at ${file}: ${path}`,
    change: files => {
      at(files).colour = 'red'
    },
    file,
    path,
    message: /isn't a key/,
  })),

  // A name two specs both define, or a spec and core.json. The specs are read in core.json's
  // order (storage, notes, slack), so the second definition is the one refused.
  {
    name: 'a format two specs define',
    change: files => {
      slack(files).formats.noteId = 'N[0-9]{6}'
    },
    file: 'capabilities/slack.json',
    path: 'formats.noteId',
    message: /"noteId" is already a format in capabilities\/notes\.json/,
  },
  {
    name: 'an enum two specs define',
    change: files => {
      slack(files).enums = { NoteState: ['draft'] }
    },
    file: 'capabilities/slack.json',
    path: 'enums.NoteState',
    message: /already an enum in capabilities\/notes\.json/,
  },
  {
    name: 'a type two specs define',
    change: files => {
      slack(files).types.NoteCard = { fields: { label: 'string' } }
    },
    file: 'capabilities/slack.json',
    path: 'types.NoteCard',
    message: /already a type in capabilities\/notes\.json/,
  },
  {
    name: 'a type with an enum\'s name',
    change: files => {
      slack(files).types.NoteState = { fields: { label: 'string' } }
    },
    file: 'capabilities/slack.json',
    path: 'types.NoteState',
    message: /already an enum in capabilities\/notes\.json/,
  },
  {
    name: 'a limit two specs define',
    change: files => {
      slack(files).limits.setBurst = { value: 1 }
    },
    file: 'capabilities/slack.json',
    path: 'limits.setBurst',
    message: /already a limit in capabilities\/storage\.json/,
  },
  {
    name: 'a limit core.json defines',
    change: files => {
      storage(files).limits.callBurst = { value: 1 }
    },
    file: 'capabilities/storage.json',
    path: 'limits.callBurst',
    message: /already a limit in core\.json/,
  },
  {
    name: 'a refusal two specs define',
    change: files => {
      slack(files).refusals['note-locked'] = { approved: '2026-12-16', message: 'Locked.' }
    },
    file: 'capabilities/slack.json',
    path: 'refusals["note-locked"]',
    message: /already a refusal in capabilities\/notes\.json/,
  },
  {
    name: 'a refusal the host gives',
    change: files => {
      storage(files).refusals['bad-call'] = { approved: '2026-12-16', message: 'Bad.' }
    },
    file: 'capabilities/storage.json',
    path: 'refusals["bad-call"]',
    message: /already a refusal in core\.json/,
  },
  {
    name: 'a permission two specs define',
    change: files => {
      slack(files).permissions['notes-read'] = {
        tier: 'standard', approved: '2026-12-16', title: 'Read notes',
      }
    },
    file: 'capabilities/slack.json',
    path: 'permissions["notes-read"]',
    message: /already a permission in capabilities\/notes\.json/,
  },
  {
    name: 'a call two specs define',
    change: files => {
      slack(files).calls['storage.set'] = structuredClone(slack(files).calls['slack.user'])
    },
    file: 'capabilities/slack.json',
    path: 'calls["storage.set"]',
    message: /already a call in capabilities\/storage\.json/,
  },
  {
    name: 'a bucket two specs define',
    change: files => {
      slack(files).buckets = { sets: { burst: 'slackHistoryDefault', perSecond: 'callBurst' } }
    },
    file: 'capabilities/slack.json',
    path: 'buckets.sets',
    message: /already a bucket in capabilities\/storage\.json/,
  },
  {
    name: 'a Swift name another type has',
    change: files => {
      notes(files).types.Note.swift = 'NoteCard'
    },
    file: 'capabilities/notes.json',
    path: 'types.Note.swift',
    message: /already a type in capabilities\/notes\.json/,
  },

  // A reference that doesn't resolve.
  {
    name: 'a type that isn\'t there',
    change: files => {
      slack(files).calls['slack.history'].answer = 'SlackPages'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].answer',
    message: /"SlackPages" isn't "null", a primitive or a format, enum or type of this spec/,
  },
  {
    name: 'an enum that isn\'t there',
    change: files => {
      notes(files).calls['notes.tidy'].args.state.type = 'NoteStates'
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.tidy"].args.state.type',
    message: /"NoteStates" isn't a primitive or a format, enum or type of this spec/,
  },
  {
    name: 'a format that isn\'t there',
    change: files => {
      slack(files).calls['slack.history'].args.channel.format = 'chanel'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.channel.format',
    message: /"chanel" isn't a format of this spec/,
  },
  {
    name: 'a map key whose format isn\'t there',
    change: files => {
      slack(files).calls['slack.thread'].sample.shape.map.key = 'channel/stamp'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.thread"].sample.shape.map.key',
    message: /needs to name a format of this spec, or two joined with "\/"/,
  },
  {
    name: 'a limit that isn\'t there',
    change: files => {
      slack(files).calls['slack.history'].args.limit.int = 'slackHistoryMost'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.limit.int',
    message: /"slackHistoryMost" isn't a limit of this spec or core\.json/,
  },
  {
    name: 'a limit of the wrong kind',
    change: files => {
      notes(files).calls['notes.write'].args.title.text = 'noteRefill'
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"].args.title.text',
    message: /"noteRefill" is a seconds limit, where a value one is needed/,
  },
  {
    name: 'a bucket\'s limit that isn\'t there',
    change: files => {
      storage(files).buckets.sets.perSecond = 'setRate'
    },
    file: 'capabilities/storage.json',
    path: 'buckets.sets.perSecond',
    message: /"setRate" isn't a limit of this spec or core\.json/,
  },
  {
    name: 'a call\'s permission that isn\'t there',
    change: files => {
      notes(files).calls['notes.list'].permission = 'notes-write'
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.list"].permission',
    message: /"notes-write" isn't a permission of this spec/,
  },
  {
    name: 'an arg\'s target that isn\'t there',
    change: files => {
      slack(files).calls['slack.history'].args.channel.target = 'slack-write'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.channel.target',
    message: /"slack-write" isn't a permission of this spec/,
  },
  {
    name: 'an example\'s grant that isn\'t there',
    change: files => {
      slack(files).examples[4].grants = ['slack-write']
    },
    file: 'capabilities/slack.json',
    path: 'examples[4].grants[0]',
    message: /"slack-write" isn't a permission of this spec/,
  },
  {
    name: 'a target\'s refusal that isn\'t there',
    change: files => {
      slack(files).permissions['slack-read'].target.refusal = 'channel-not-picked'
    },
    file: 'capabilities/slack.json',
    path: 'permissions["slack-read"].target.refusal',
    message: /"channel-not-picked" isn't a refusal of this spec or core\.json/,
  },
  {
    name: 'an example\'s sample that isn\'t there',
    change: files => {
      slack(files).examples[0].sample = 'demos'
    },
    file: 'capabilities/slack.json',
    path: 'examples[0].sample',
    message: /"demos" isn't a sample of this spec/,
  },
  {
    name: 'an example\'s call that isn\'t there',
    change: files => {
      storage(files).examples[0].call = 'storage.got'
    },
    file: 'capabilities/storage.json',
    path: 'examples[0].call',
    message: /"storage\.got" isn't a call of this spec/,
  },
  {
    name: 'an example\'s refusal that isn\'t there',
    change: files => {
      storage(files).examples[5].refused = 'bad-inputs'
    },
    file: 'capabilities/storage.json',
    path: 'examples[5].refused',
    message: /"bad-inputs" isn't a refusal of this spec or core\.json/,
  },
  {
    name: 'an unknown-call example naming a call a spec defines',
    change: files => {
      storage(files).examples[6].call = 'slack.user'
    },
    file: 'capabilities/storage.json',
    path: 'examples[6].call',
    message: /"slack\.user" is a call a spec defines/,
  },

  // A pattern outside the grammar.
  ...badPatterns.map(([what, pattern]): BadCase => ({
    name: `a pattern with ${what}`,
    change: files => {
      slack(files).formats.user = pattern
    },
    file: 'capabilities/slack.json',
    path: 'formats.user',
    message: /isn't in the safe grammar/,
  })),
  {
    name: 'a pattern count naming a limit that isn\'t a range',
    change: files => {
      storage(files).formats.key = '[a-z0-9._-]{setBurst}'
    },
    file: 'capabilities/storage.json',
    path: 'formats.key',
    message: /\{setBurst\} doesn't name a range limit/,
  },

  // An em dash in any text.
  {
    name: 'an em dash in a spec\'s doc',
    change: files => {
      notes(files).doc[0] = `Notes ${emDash} and jobs`
    },
    file: 'capabilities/notes.json',
    path: 'doc[0]',
    message: /em dash/,
  },
  {
    name: 'an em dash in a call\'s doc',
    change: files => {
      notes(files).calls['notes.list'].doc[0] = `The notes ${emDash} newest first.`
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.list"].doc[0]',
    message: /em dash/,
  },
  {
    name: 'an em dash in a type\'s doc',
    change: files => {
      slack(files).types.SlackPage.doc[1] = `the first read ${emDash} and pending.`
    },
    file: 'capabilities/slack.json',
    path: 'types.SlackPage.doc[1]',
    message: /em dash/,
  },
  {
    name: 'an em dash in a permission\'s title',
    change: files => {
      slack(files).permissions['slack-read'].title = `Read messages ${emDash} public ones`
    },
    file: 'capabilities/slack.json',
    path: 'permissions["slack-read"].title',
    message: /em dash/,
  },
  {
    name: 'an em dash in a refusal\'s message',
    change: files => {
      core(files).refusals['call-failed'].message = `Bifrost couldn't finish ${emDash} try again.`
    },
    file: 'core.json',
    path: 'refusals["call-failed"].message',
    message: /em dash/,
  },

  // A call with no doc, or with no example that answers or none that's refused.
  {
    name: 'a call with no doc',
    change: files => {
      delete notes(files).calls['notes.write'].doc
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"]',
    message: /a call needs "doc"/,
  },
  {
    name: 'a call whose doc has no lines',
    change: files => {
      notes(files).calls['notes.write'].doc = []
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"].doc',
    message: /needs to be a list of lines with some text in it/,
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
    message: /a call needs an example that answers/,
  },
  {
    name: 'a call with no example that\'s refused',
    change: files => {
      const examples: { call: string }[] = notes(files).examples
      notes(files).examples = examples.filter(
        example => example.call !== 'notes.write' || !('refused' in example),
      )
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.write"]',
    message: /a call needs an example that's refused/,
  },

  // core.json's lists.
  {
    name: 'core.json naming a spec that isn\'t there',
    change: files => {
      core(files).capabilities.push('links')
    },
    file: 'core.json',
    path: 'capabilities[3]',
    message: /there's no capabilities\/links\.json/,
  },
  {
    name: 'a refusalOrder code no spec defines',
    change: files => {
      core(files).refusalOrder.push('job-failed')
    },
    file: 'core.json',
    path: 'refusalOrder[11]',
    message: /"job-failed" isn't a refusal core\.json or a spec defines/,
  },
  {
    name: 'a refusalOrder code listed twice',
    change: files => {
      core(files).refusalOrder.push('bad-input')
    },
    file: 'core.json',
    path: 'refusalOrder[11]',
    message: /"bad-input" is listed twice/,
  },
  {
    name: 'a refusalOrder code the host gives',
    change: files => {
      core(files).refusalOrder.push('bad-call')
    },
    file: 'core.json',
    path: 'refusalOrder[11]',
    message: /"bad-call" is the host's/,
  },

  // A spec's raw text, which holds only ASCII.
  {
    name: 'a character outside ASCII in a spec\'s raw text',
    change: () => {},
    raw: files => ({
      'capabilities/storage.json': JSON.stringify(storage(files), null, 2),
    }),
    file: 'capabilities/storage.json',
    path: '',
    message: /holds U\+200B at line \d+, column \d+, which needs to be written as a \\u escape/,
  },

  // since runs from 2 to the spec's version, and core.json has none.
  {
    name: 'since in a spec at version 1',
    change: files => {
      slack(files).calls['slack.user'].since = 2
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.user"].since',
    message: /only a spec past version 1 can say since/,
  },
  {
    name: 'since past the spec\'s version',
    change: files => {
      notes(files).calls['notes.list'].since = 3
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.list"].since',
    message: /needs to be a whole number from 2 to 2/,
  },
  {
    name: 'since of 1',
    change: files => {
      notes(files).limits.noteList.since = 1
    },
    file: 'capabilities/notes.json',
    path: 'limits.noteList.since',
    message: /needs to be a whole number from 2 to 2/,
  },
  {
    name: 'since in core.json',
    change: files => {
      core(files).limits.callBurst.since = 2
    },
    file: 'core.json',
    path: 'limits.callBurst.since',
    message: /isn't a key/,
  },

  // A long string in an example.
  {
    name: 'a $repeat of no times',
    change: files => {
      storage(files).examples[4].args.key.times = 0
    },
    file: 'capabilities/storage.json',
    path: 'examples[4].args.key.times',
    message: /from 1 to 100000/,
  },
  {
    name: 'a $repeat of too many times',
    change: files => {
      storage(files).examples[4].args.key.times = 100_001
    },
    file: 'capabilities/storage.json',
    path: 'examples[4].args.key.times',
    message: /from 1 to 100000/,
  },
  {
    name: 'a $repeat as an example\'s args',
    change: files => {
      storage(files).examples[4].args = { $repeat: 'k', times: 2 }
    },
    file: 'capabilities/storage.json',
    path: 'examples[4].args',
    message: /needs to be an object/,
  },

  // The rest of what a spec can get wrong.
  {
    name: 'a spec whose capability isn\'t its file\'s name',
    change: files => {
      notes(files).capability = 'note'
    },
    file: 'capabilities/notes.json',
    path: 'capability',
    message: /needs to be "notes", the spec's file name/,
  },
  {
    name: 'a day that isn\'t one',
    change: files => {
      slack(files).refusals['channel-not-chosen'].approved = '2026-02-30'
    },
    file: 'capabilities/slack.json',
    path: 'refusals["channel-not-chosen"].approved',
    message: /needs to be a day written as yyyy-mm-dd/,
  },
  {
    name: 'a call with no permission in a spec with two',
    change: files => {
      delete notes(files).calls['notes.list'].permission
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.list"]',
    message: /a call needs "permission" in a spec with more than one/,
  },
  {
    name: 'a call other than storage.get skipping the secret filter',
    change: files => {
      slack(files).calls['slack.user'].filterAnswer = false
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.user"].filterAnswer',
    message: /only storage\.get can skip the secret filter/,
  },
  {
    name: 'an int default outside the arg\'s range',
    change: files => {
      slack(files).calls['slack.history'].args.limit.default = 51
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.limit.default',
    message: /needs to be in the arg's range, 1 to 50/,
  },
  {
    name: 'an enum default that isn\'t one of its values',
    change: files => {
      notes(files).calls['notes.tidy'].args.state.default = 'drafted'
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.tidy"].args.state.default',
    message: /needs to be a value of the enum/,
  },
  {
    name: 'an arg that isn\'t its target\'s format',
    change: files => {
      slack(files).calls['slack.history'].args.channel = { type: 'string', target: 'slack-read' }
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.history"].args.channel',
    message: /needs to be its format, "channel"/,
  },
  {
    name: 'a oneOf of types with the same keys',
    change: files => {
      notes(files).types.NoteJSON.fields = { text: 'json' }
    },
    file: 'capabilities/notes.json',
    path: 'calls["notes.tidy"].answer.oneOf[1]',
    message: /has the same keys as "NoteText"/,
  },
  {
    name: 'a list unique on a field its type doesn\'t have',
    change: files => {
      slack(files).calls['slack.channels'].sample.shape.unique = 'key'
    },
    file: 'capabilities/slack.json',
    path: 'calls["slack.channels"].sample.shape.unique',
    message: /"key" isn't a field of the list's type/,
  },
  {
    name: 'a form that\'s two forms at once',
    change: files => {
      slack(files).types.SlackPage.fields.pending = { int: [0, 1], kept: 4 }
    },
    file: 'capabilities/slack.json',
    path: 'types.SlackPage.fields.pending',
    message: /a form can't be "int" and "kept" at once/,
  },
  {
    name: 'null anywhere but an answer',
    change: files => {
      slack(files).types.SlackUser.fields.name = 'null'
    },
    file: 'capabilities/slack.json',
    path: 'types.SlackUser.fields.name',
    message: /"null" isn't a primitive or a format, enum or type of this spec/,
  },
  {
    name: 'a sample value for a call with no sample',
    change: files => {
      notes(files).samples.demo['notes.read'] = []
    },
    file: 'capabilities/notes.json',
    path: 'samples.demo["notes.read"]',
    message: /isn't a call of this spec with a sample, or the "at" of one/,
  },
  {
    name: 'an example that answers and is refused',
    change: files => {
      slack(files).examples[1].answer = null
    },
    file: 'capabilities/slack.json',
    path: 'examples[1]',
    message: /an example needs exactly one of "answer" or "refused"/,
  },
]

test('aGoodFixturePasses', () => {
  const { core, specs } = loadSpecs(good)
  assert.deepEqual(core.capabilities, ['storage', 'notes', 'slack'])
  assert.deepEqual(specs.map(spec => spec.capability), ['storage', 'notes', 'slack'])
  // A section a spec leaves out loads as an empty one.
  assert.deepEqual(specs[0].permissions, {})
  assert.deepEqual(specs[0].enums, {})
  assert.deepEqual(specs[0].types, {})
  assert.equal(specs[2].calls['slack.history'].client, 'history(channel, { limit })')
})

test('eachBadSpecIsRefused', async t => {
  for (const bad of badCases) {
    await t.test(bad.name, () => {
      const files = goodFiles()
      bad.change(files)
      const found = problems(write(files, bad.raw?.(files)))
      const expected = `${bad.file}: ${bad.path}: ${bad.message}`
      assert.ok(
        found.some(problem =>
          problem.file === bad.file &&
          problem.path === bad.path &&
          bad.message.test(problem.message)),
        `wanted ${expected}, got:\n${found.map(problemLine).join('\n')}`,
      )
    })
  }
})

test('aSpecFileCoreJsonDoesntListIsRefused', () => {
  const root = write(goodFiles(), { 'capabilities/links.json': '{}\n' })
  assert.deepEqual(problems(root), [
    { file: 'capabilities/links.json', path: '', message: 'core.json doesn\'t list it' },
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
      message: 'a $repeat can only go in an example\'s args or answer',
    },
    {
      file: 'capabilities/slack.json',
      path: 'samples.demo["slack.history"].C0123ABCD[0].text',
      message: 'a $repeat can only go in an example\'s args or answer',
    },
  ])
})

test('theGrammarTakesTodaysPatterns', () => {
  const limits = new Set(['storageKey'])
  const today = [
    'C[A-Z0-9]{8,12}',
    '[UW][A-Z0-9]{8,12}',
    '[0-9]{10}\\.[0-9]{6}',
    '[a-z0-9._-]{storageKey}',
  ]
  for (const pattern of today) assert.ok(isSafePattern(pattern, limits), pattern)
  const code = (char: string) => char.charCodeAt(0)
  assert.deepEqual(parsePattern('[a-z0-9._-]{storageKey}', limits), {
    atoms: [{
      ranges: [
        [code('a'), code('z')],
        [code('0'), code('9')],
        [code('.'), code('.')],
        [code('_'), code('_')],
        [code('-'), code('-')],
      ],
      count: { limit: 'storageKey' },
    }],
  })
  assert.deepEqual(parsePattern('[0-9]{10}\\.[0-9]{6}', limits), {
    atoms: [
      { ranges: [[code('0'), code('9')]], count: { min: 10, max: 10 } },
      { ranges: [[code('.'), code('.')]], count: { min: 1, max: 1 } },
      { ranges: [[code('0'), code('9')]], count: { min: 6, max: 6 } },
    ],
  })
})

test('theGrammarRefusesEverythingElse', () => {
  const limits = new Set(['storageKey'])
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
  assert.throws(() => loadSpecs(root), (error: unknown) => {
    assert.ok(error instanceof SpecError)
    const path = 'calls["slack.history"].args.limit.default'
    assert.deepEqual(error.problems, [{ file: 'capabilities/slack.json', path, message }])
    assert.equal(error.message, `capabilities/slack.json: ${path}: ${message}`)
    return true
  })
})
