// Tests the wire lock and the plan the generator makes from it: the revision each change gets and
// when each item came, what's refused whatever else changes, for the specs and for core.json, what
// wording leaves alone and what policy change a person reviews, that the lock's history has to
// match its entry, and that a breach stops the generator writing anything, with --check or without.
// Each case changes a copy of the good fixture's loaded specs and plans it against the fixture's
// own lock, as a release shipped it (shipped.ts), so it tests the rules rather than the checker,
// while base.test.ts plans against a base commit's lock. Vitest runs this file as it is: pnpm exec
// vitest run protocol/test/lock.test.ts, from modules/.
import assert from 'node:assert/strict'
import {
  chmodSync,
  cpSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join, relative } from 'node:path'

import { afterAll, describe, test } from 'vitest'

import { loadSpecs, SpecError } from '../src/check.ts'
import { limitText } from '../src/compare.ts'
import type { Lock } from '../src/lock.ts'
import { coreFingerprint, fingerprint, lockText, readLock, surface } from '../src/lock.ts'
import { OutputError } from '../src/outputs.ts'
import type { EntryPlan } from '../src/plan.ts'
import { planLock, stepSummary, summaryLines } from '../src/plan.ts'
import { nothingReleased } from '../src/released.ts'
import type { RunOptions } from '../src/run.ts'
import { run, seedSha256, writeAll } from '../src/run.ts'
import type { Spec, Specs } from '../src/spec.ts'
import { planShipped } from './shipped.ts'

// A spec, core.json or lock as a case changes it. Many cases give it a shape its type rules out,
// as that's what they test, so it's left loose.
// biome-ignore lint/suspicious/noExplicitAny: a case changes it into shapes its type rules out
type Loose = any

const good = join(import.meta.dirname, 'fixtures', 'good')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-lock-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

// A test's own repo has no modules.md, so its runs write no tables.
const noDocs: RunOptions = { noDocs: true }

const fresh = (): Specs => loadSpecs(good)
// The fixture's lock, which has notes at 2 and every other capability at 1, and which every case
// plans its change against.
const lockedText = readFileSync(join(good, 'wire.lock.json'), 'utf8')
const locked: Lock = readLock(lockedText)

// A copy of the fixture's specs with one changed.
function changed(name: string, change: (spec: Loose) => void, from: Specs = fresh()): Specs {
  const specs = structuredClone(from)
  change(specs.specs.find(each => each.capability === name) as Spec)
  return specs
}

// What the plan's summary says changed in one capability of the good fixture's specs.
const changesOf = (name: string, change: (spec: Loose) => void) => {
  const plan = planShipped(locked, changed(name, change))
  assert.deepEqual(plan.breaches, [])
  return plan.entries.find(entry => entry.name === name)?.changes
}

const revisions = (lock: Lock) =>
  Object.fromEntries([
    ['core', lock.core.revision],
    ...Object.entries(lock.capabilities).map(([name, entry]) => [name, entry.revision]),
  ])

test('theFixturesLockIsWhatItsSpecsMake', () => {
  // Generating again from the same specs and the same base changes nothing, byte for byte.
  const plan = planShipped(locked, fresh())
  assert.deepEqual(plan.breaches, [])
  assert.equal(lockText(plan.lock), lockedText)
  assert.equal(lockText(planShipped(plan.lock, fresh()).lock), lockedText)
  assert.deepEqual(revisions(plan.lock), { core: 1, storage: 1, notes: 2, slack: 1, board: 1 })
  assert.ok(plan.entries.every(entry => entry.from === entry.to && entry.added.length === 0))
})

test('aNewSpecStartsAt1WithEveryItemAt1', () => {
  const lock = structuredClone(locked)
  delete lock.capabilities.notes
  const plan = planShipped(lock, fresh())
  assert.deepEqual(plan.breaches, [])
  assert.equal(plan.lock.capabilities.notes.revision, 1)
  const notes = plan.entries.find(entry => entry.name === 'notes')
  assert.equal(notes?.from, undefined)
  assert.ok(notes?.added.some(({ item }) => item === 'the call notes.list'))
  assert.ok(notes?.added.every(({ revision }) => revision === 1))
  const history = JSON.stringify(plan.lock.capabilities.notes.introduced)
  assert.deepEqual(new Set(history.match(/:\d+/g)), new Set([':1']))
})

test('aChangeGoesUpByOneFromTheBaseHoweverManyEditsMakeIt', () => {
  const slower = (spec: Loose) => {
    spec.limits.storageWriteEvery.seconds = 2
  }
  const once = planShipped(locked, changed('storage', slower))
  assert.deepEqual(once.breaches, [])
  assert.deepEqual(revisions(once.lock), { core: 1, storage: 2, notes: 2, slack: 1, board: 1 })
  assert.deepEqual(
    once.entries.find(entry => entry.name === 'storage'),
    {
      name: 'storage',
      from: 1,
      to: 2,
      added: [],
      changes: [],
      narrows: false,
      refused: [],
      review: ['the limit storageWriteEvery went from 1s to 2s'],
    },
  )
  // A second edit on the same branch is still one revision from the base, and so is planning
  // again against the same base from the lock the first run wrote.
  const twice = changed('storage', spec => {
    slower(spec)
    spec.limits.storageWriteMost.seconds = 12
  })
  assert.equal(planShipped(locked, twice).lock.capabilities.storage.revision, 2)
  assert.equal(lockText(planShipped(locked, twice).lock), lockText(planShipped(locked, twice).lock))
  // Once the first change has landed, it's the base, and the next change goes on from it.
  const landed = planShipped(
    once.lock,
    changed(
      'storage',
      spec => {
        spec.limits.storageWriteMost.seconds = 12
      },
      changed('storage', slower),
    ),
  )
  assert.equal(landed.lock.capabilities.storage.revision, 3)
})

test('takingEveryEditBackGivesTheBaseBack', () => {
  const edited = changed('slack', spec => {
    spec.calls['slack.team'] = { client: 'team()', args: {}, answer: 'string', doc: ['Name.'] }
  })
  assert.equal(planShipped(locked, edited).lock.capabilities.slack.revision, 2)
  const reverted = changed(
    'slack',
    spec => {
      delete spec.calls['slack.team']
    },
    edited,
  )
  assert.equal(lockText(planShipped(locked, reverted).lock), lockedText)
})

test('newItemsComeWithTheNewRevisionAndOldOnesKeepTheirs', () => {
  const plan = planShipped(
    locked,
    changed('slack', spec => {
      spec.calls['slack.team'] = { client: 'team()', args: {}, answer: 'string', doc: ['Name.'] }
      spec.calls['slack.thread'].args.limit = { int: 'slackHistory', optional: true }
      spec.calls['slack.thread'].client = 'thread(channel, ts, { limit })'
      spec.types.SlackMessage.fields.pinned = 'bool'
    }),
  )
  assert.deepEqual(plan.breaches, [])
  const slack = plan.lock.capabilities.slack.introduced
  assert.equal(plan.lock.capabilities.slack.revision, 2)
  assert.equal(slack.calls['slack.team'], 2)
  assert.equal(slack.calls['slack.history'], 1)
  assert.deepEqual(slack.args['slack.thread'], { channel: 1, ts: 1, limit: 2 })
  assert.equal(slack.fields.SlackMessage.pinned, 2)
  assert.equal(slack.fields.SlackMessage.edited, 1)
  assert.deepEqual(plan.entries.find(entry => entry.name === 'slack')?.added, [
    { item: 'the call slack.team', revision: 2 },
    { item: "slack.thread's arg limit", revision: 2 },
    { item: "SlackMessage's field pinned", revision: 2 },
  ])

  // notes is at 2, so an arg added to an old call comes in at 3, while what came at 2 stays at 2.
  const notes = planShipped(
    locked,
    changed('notes', spec => {
      spec.calls['notes.write'].args.pinned = { type: 'bool', default: false }
      spec.calls['notes.write'].client = 'write(title, body, { cards, parent, topic, pinned })'
    }),
  ).lock.capabilities.notes
  assert.equal(notes.revision, 3)
  assert.equal(notes.introduced.args['notes.write'].pinned, 3)
  assert.equal(notes.introduced.args['notes.write'].title, 1)
  assert.equal(notes.introduced.calls['notes.list'], 2)
  assert.equal(notes.introduced.fields.Note.tags, 2)
  assert.equal(notes.introduced.limits.noteList, 2)
})

test('aDocChangeLeavesTheFingerprint', () => {
  const before = fresh().specs.map(spec => fingerprint(spec, fresh().core))
  const specs = structuredClone(fresh())
  for (const spec of specs.specs) {
    spec.doc = ['Another doc.']
    spec.examples = spec.examples.slice(0, 1)
    for (const call of Object.values(spec.calls)) {
      call.doc = ['Another doc.']
      call.client = call.client.replace(/^[a-z]+/, 'renamed')
    }
    for (const type of Object.values(spec.types)) {
      type.doc = ['Another doc.']
      delete type.swift
    }
    for (const permission of Object.values(spec.permissions)) permission.title = 'Another title'
  }
  assert.deepEqual(
    specs.specs.map(spec => fingerprint(spec, specs.core)),
    before,
  )
  const plan = planShipped(locked, specs)
  assert.deepEqual(plan.breaches, [])
  assert.deepEqual(revisions(plan.lock), revisions(locked))
})

// A capability's title is how a diagnostic names it and nothing a module can notice, so giving
// one, changing it or taking it away leaves the lock as it was, byte for byte, with every
// fingerprint and revision in it. The fixture's slack has a title and its notes hasn't.
const titleChanges: { change: string; capability: string; apply: (spec: Loose) => void }[] = [
  {
    change: 'a new title for slack',
    capability: 'slack',
    apply: spec => {
      spec.title = 'Slack messages'
    },
  },
  {
    change: "slack's title taken away",
    capability: 'slack',
    apply: spec => {
      delete spec.title
    },
  },
  {
    change: 'a title for notes, which had none',
    capability: 'notes',
    apply: spec => {
      spec.title = 'Notes'
    },
  },
]

test.each(titleChanges)('$change leaves the lock as it was', ({ capability, apply }) => {
  const titled = fresh()
  assert.equal(titled.specs.find(spec => spec.capability === 'slack')?.title, 'Slack')
  assert.equal(titled.specs.find(spec => spec.capability === 'notes')?.title, undefined)
  const plan = planShipped(locked, changed(capability, apply, titled))
  assert.deepEqual(plan.breaches, [])
  assert.equal(lockText(plan.lock), lockedText)
  assert.ok(plan.entries.every(entry => entry.from === entry.to && entry.added.length === 0))
})

// Each narrowing is refused, and the plan lists it under its capability, and as a breach after
// the spec file to edit.
function refused(name: string, change: (spec: Loose) => void, wanted: string[]) {
  const plan = planShipped(locked, changed(name, change))
  assert.deepEqual(
    plan.breaches,
    wanted.map(line => `capabilities/${name}.json: ${line}`),
  )
  assert.deepEqual(plan.entries.find(entry => entry.name === name)?.refused, wanted)
}

// A table of changes the plan refuses, each a test named by what the plan says about it, or by a
// name of its own where two changes give the same lines.
interface Refusal {
  readonly capability: string
  readonly change: (spec: Loose) => void
  readonly wanted: string[]
  readonly name?: string
}
const refusals = (rows: Refusal[]) =>
  rows.map(row => ({ ...row, name: row.name ?? row.wanted.join('; ') }))

describe('aCallArgFieldOrCodeThatGoesIsRefused', () => {
  test.each(
    refusals([
      {
        capability: 'slack',
        change: spec => {
          delete spec.calls['slack.user']
        },
        wanted: ['the call slack.user is gone'],
      },
      {
        capability: 'slack',
        change: spec => {
          delete spec.calls['slack.history'].args.limit
        },
        wanted: ["slack.history's arg limit is gone"],
      },
      {
        capability: 'slack',
        change: spec => {
          delete spec.types.SlackMessage.fields.edited
        },
        wanted: ["SlackMessage's field edited is gone"],
      },
      {
        capability: 'slack',
        change: spec => {
          delete spec.refusals['slack-not-connected']
        },
        wanted: ['the refusal slack-not-connected is gone'],
      },
      {
        capability: 'notes',
        change: spec => {
          spec.enums.NoteState = ['draft', 'done']
        },
        wanted: ['the enum NoteState lost the value needs-you'],
      },
      {
        capability: 'notes',
        change: spec => {
          delete spec.permissions['notes-tidy']
          spec.calls['notes.tidy'].permission = 'notes-read'
        },
        wanted: [
          'the permission notes-tidy is gone',
          'notes.tidy needs notes-read now, not notes-tidy',
        ],
      },
      {
        capability: 'slack',
        change: spec => {
          delete spec.types.SlackUser
          spec.calls['slack.user'].answer = 'json'
        },
        wanted: ['the type SlackUser is gone', "slack.user's answer has another shape now"],
      },
    ]),
  )('$name', ({ capability, change, wanted }) => refused(capability, change, wanted))
})

describe('anArgTurnedRequiredIsRefused', () => {
  test.each(
    refusals([
      {
        capability: 'slack',
        change: spec => {
          delete spec.calls['slack.history'].args.limit.default
        },
        wanted: ["slack.history's arg limit is needed now, where it could be left out"],
      },
      {
        capability: 'notes',
        change: spec => {
          spec.calls['notes.write'].args.colour = 'string'
        },
        wanted: ["notes.write's new arg colour is needed, so old calls fail"],
      },
      // A new field in a type an arg takes would refuse what modules send without it.
      {
        capability: 'notes',
        change: spec => {
          spec.types.NoteCard.fields.colour = 'string'
        },
        wanted: ["NoteCard's new field colour would refuse what modules send without it"],
      },
    ]),
  )('$name', ({ capability, change, wanted }) => refused(capability, change, wanted))
})

describe('aSmallerRangeOrTextCapIsRefused', () => {
  test.each(
    refusals([
      {
        capability: 'slack',
        change: spec => {
          spec.limits.slackHistory.range = [1, 40]
        },
        wanted: [
          "slack.history's arg limit takes less than it did",
          'the limit slackHistory went down from 1\u201350 to 1\u201340',
        ],
      },
      {
        capability: 'notes',
        change: spec => {
          spec.limits.noteTitle.value = 60
        },
        wanted: [
          "notes.write's arg title takes less than it did",
          'the limit noteTitle went down from 80 to 60',
        ],
      },
      {
        capability: 'notes',
        change: spec => {
          spec.calls['notes.write'].args.body.min = 1
        },
        wanted: ["notes.write's arg body takes less than it did"],
      },
      {
        capability: 'notes',
        change: spec => {
          spec.limits.noteCards.value = 4
        },
        wanted: ["notes.write's arg cards takes less than it did"],
      },
      {
        capability: 'slack',
        change: spec => {
          spec.calls['slack.history'].args.limit.default = 20
        },
        wanted: ["slack.history's arg limit has another default"],
      },
      // An answer field of another shape, nullable included, is refused too.
      {
        capability: 'slack',
        change: spec => {
          spec.types.SlackMessage.fields.ts = { nullable: 'ts' }
        },
        wanted: ["SlackMessage's field ts has another shape now"],
      },
    ]),
  )('$name', ({ capability, change, wanted }) => refused(capability, change, wanted))
})

// A cap a module's arg meets through a type is still the arg's cap, so lowering it narrows the
// call however the arg names the type.
test('aSmallerCapInATypeAnArgTakesIsRefused', () => {
  refused(
    'notes',
    spec => {
      spec.limits.noteLabel.value = 30
    },
    [
      "NoteCard's field label takes less than it did",
      'the limit noteLabel went down from 40 to 30',
    ],
  )
  // Raising it only takes more, so it goes on to the next revision.
  const plan = planShipped(
    locked,
    changed('notes', spec => {
      spec.limits.noteLabel.value = 60
    }),
  )
  assert.deepEqual(plan.breaches, [])
  assert.equal(plan.lock.capabilities.notes.revision, 3)
})

// A module reads an answer as it is, so any change to a cap an answer names, or a type only an
// answer reaches, is another shape, whichever way the cap moves.
describe('aCapAnAnswerNamesKeepsItsValue', () => {
  test.each(
    refusals([
      {
        name: 'a lower cap on the rows notes.list gives',
        capability: 'notes',
        change: spec => {
          spec.limits.noteRows.value = 100
        },
        wanted: ["notes.list's answer has another shape now"],
      },
      {
        name: 'a higher cap on the rows notes.list gives',
        capability: 'notes',
        change: spec => {
          spec.limits.noteRows.value = 300
        },
        wanted: ["notes.list's answer has another shape now"],
      },
    ]),
  )('$name', ({ capability, change, wanted }) => refused(capability, change, wanted))
})

describe('aCapInATypeOnlyAnAnswerReachesKeepsItsValue', () => {
  test.each(
    refusals([
      {
        capability: 'notes',
        change: spec => {
          spec.limits.noteViews.range = [0, 2000000]
        },
        wanted: ["Note's field views has another shape now"],
      },
    ]),
  )('$name', ({ capability, change, wanted }) => refused(capability, change, wanted))
})

describe('aChangedFormatIsRefused', () => {
  test.each(
    refusals([
      {
        capability: 'slack',
        change: spec => {
          spec.formats.user = '[U][A-Z0-9]{8,12}'
        },
        wanted: ["the format user's pattern changed"],
      },
      {
        capability: 'storage',
        change: spec => {
          spec.limits.storageKey.range = [1, 32]
        },
        wanted: [
          "the format key's pattern changed",
          'the limit storageKey went down from 1\u201364 to 1\u201332',
        ],
      },
      {
        capability: 'slack',
        change: spec => {
          delete spec.formats.user
          spec.types.SlackMessage.fields.user = { nullable: 'ts' }
          spec.types.SlackUser.fields.id = 'ts'
          spec.calls['slack.user'].args.id = 'ts'
        },
        wanted: [
          'the format user is gone',
          "SlackMessage's field user has another shape now",
          "SlackUser's field id has another shape now",
          "slack.user's arg id takes less than it did",
        ],
      },
    ]),
  )('$name', ({ capability, change, wanted }) => refused(capability, change, wanted))
})

// The surface keeps each limit a form names with its kind and unit, so a change of either shows.
// The kind is what the forms naming the limit check against, so a change of kind is refused
// through them, while no form measures by the unit, which only the docs show, so a new unit takes
// the next revision and a person reviews it.
test('theSurfaceKeepsEachLimitsKindAndUnit', () => {
  const notes = fresh().specs.find(spec => spec.capability === 'notes') as Spec
  const limits = surface(notes, fresh().core).limits
  assert.deepEqual([limits.noteTitle, limits.noteList], [{ value: 80 }, { range: [1, 50] }])

  const unit = planShipped(
    locked,
    changed('notes', spec => {
      spec.limits.noteTitle.unit = 'bytes'
    }),
  )
  assert.deepEqual(unit.breaches, [])
  assert.deepEqual(unit.lock.capabilities.notes.surface.limits.noteTitle, {
    value: 80,
    unit: 'bytes',
  })
  const entry = unit.entries.find(each => each.name === 'notes')
  assert.deepEqual(
    [entry?.from, entry?.to, entry?.review],
    [2, 3, ["the limit noteTitle's unit went from none to bytes"]],
  )

  refused(
    'notes',
    spec => {
      spec.limits.noteTitle = { seconds: 80, time: 'wait' }
    },
    [
      "notes.write's arg title takes less than it did",
      "a module can't read the limit noteTitle any more",
    ],
  )
  refused(
    'notes',
    spec => {
      spec.limits.noteRows = { range: [0, 200] }
    },
    ["notes.list's answer has another shape now"],
  )

  // A limit of core.json's that a spec names is in that spec's surface with its unit too, which
  // is the only place it's kept, as neither the core's fingerprint nor policy holds it.
  const named = changed('notes', spec => {
    spec.calls['notes.write'].args.title = { text: 'callBurst' }
  })
  const base = planShipped(locked, named).lock
  const plan = planShipped(
    base,
    coreChanged(core => {
      core.limits.callBurst.unit = 'bytes'
    }, named),
  )
  assert.deepEqual(plan.breaches, [])
  assert.deepEqual(revisions(plan.lock), {
    ...revisions(base),
    notes: base.capabilities.notes.revision + 1,
  })
  assert.deepEqual(plan.entries.find(each => each.name === 'notes')?.review, [
    "the limit callBurst's unit went from none to bytes",
  ])
})

test('aWiderArgTakesTheNextRevision', () => {
  // A format that gives way to any string, or any form to json, takes everything it did.
  const plan = planShipped(
    locked,
    changed('slack', spec => {
      spec.calls['slack.user'].args.id = 'string'
      spec.calls['slack.history'].args.channel = { type: 'json', target: 'slack-read' }
    }),
  )
  assert.deepEqual(plan.breaches, [])
  assert.equal(plan.lock.capabilities.slack.revision, 2)
})

// Wording and the sample settings only sample mode reads aren't what a module relies on, so they
// leave every revision alone, though the generated files still change with them (see
// aWordingChangeStillMakesTheOutputsStale).
test('aWordingOrSampleChangeLeavesTheRevision', () => {
  const specs = changed(
    'slack',
    spec => {
      spec.refusals['channel-not-chosen'].message = "The user didn't choose this channel."
      spec.permissions['slack-read'].title = 'Read the channels you pick'
      spec.calls['slack.history'].sample = { custom: true }
    },
    changed(
      'notes',
      spec => {
        spec.calls['notes.tidy'].sample = { shape: 'string', custom: true }
        delete spec.calls['notes.list'].sample
      },
      coreChanged(core => {
        core.refusals['too-fast'].message = 'This module is calling too fast, so wait a moment.'
      }),
    ),
  )
  const plan = planShipped(locked, specs)
  assert.deepEqual(plan.breaches, [])
  assert.equal(lockText(plan.lock), lockedText)
})

test('aWordingChangeStillMakesTheOutputsStale', () => {
  const { root, protocol } = generated()
  edit(protocol, 'slack', spec => {
    spec.refusals['channel-not-chosen'].message = "The user didn't choose this channel."
  })
  const result = run(protocol, root, true, noDocs)
  assert.deepEqual(result.breaches, [])
  assert.ok(result.stale.length > 0)
  assert.ok(!result.stale.includes('modules/protocol/wire.lock.json'))
  assert.ok(result.plan.every(entry => entry.from === entry.to))
})

// The wire sends an arg by its name and an enum value, a code or a permission one at a time,
// Swift holds an enum's values and a text's hidden characters as sets, a reader tells a oneOf's
// types apart by their keys, and the order of permissions is only the order an approval lists
// them in, so putting any of them in another order leaves every revision as it was, and so does
// the order of the calls, types and fields.
test('anOrderNothingReadsLeavesTheRevision', () => {
  const reversed = (record: Record<string, unknown>) =>
    Object.fromEntries(Object.entries(record).reverse())
  const specs = coreChanged(
    core => {
      core.refusalOrder.reverse()
      core.refusals = reversed(core.refusals)
      core.hostRefusals.reverse()
    },
    changed('notes', spec => {
      spec.enums.NoteState.reverse()
      spec.permissions = reversed(spec.permissions)
      spec.calls['notes.tidy'].answer.oneOf.reverse()
      spec.calls['notes.write'].args.body.lines = '\t\n'
      spec.calls['notes.write'].args = reversed(spec.calls['notes.write'].args)
      spec.calls = reversed(spec.calls)
      spec.types.Note.fields = reversed(spec.types.Note.fields)
      spec.types = reversed(spec.types)
    }),
  )
  const plan = planShipped(locked, specs)
  assert.deepEqual(plan.breaches, [])
  assert.deepEqual(revisions(plan.lock), revisions(locked))
  assert.equal(coreFingerprint(specs.core), locked.core.sha256)
  assert.deepEqual(
    specs.specs.map(spec => fingerprint(spec, specs.core)),
    specs.specs.map(spec => locked.capabilities[spec.capability].sha256),
  )
})

// A map's key is its formats joined in order, so a module reading one would meet keys of another
// shape when the order changes.
test('anOrderAModuleReadsStillCounts', () => {
  const withMap = changed('slack', spec => {
    spec.types.SlackPage.fields.seen = { map: { key: 'channel/ts', value: 'bool' } }
  })
  const base = planShipped(locked, withMap).lock
  assert.deepEqual(
    planShipped(
      base,
      changed(
        'slack',
        spec => {
          spec.types.SlackPage.fields.seen.map.key = 'ts/channel'
        },
        withMap,
      ),
    ).breaches,
    ["capabilities/slack.json: SlackPage's field seen has another shape " + 'now'],
  )
})

// A module paced to the old rate would be refused more often, so a bucket that allows fewer
// calls, by its burst or its refill, is refused, and so is a call moved to such a bucket, or to a
// bucket where it had none of its own. A rate that only allows more takes the next revision.
describe('aRateThatAllowsFewerCallsIsRefused', () => {
  test.each(
    refusals([
      {
        capability: 'notes',
        change: spec => {
          spec.limits.noteBurst.value = 9
        },
        wanted: ['noteWrites.burst decreased from 10 to 9'],
      },
      {
        capability: 'notes',
        change: spec => {
          spec.limits.noteRefill.seconds = 7
        },
        wanted: ['noteWrites.refillEvery increased from 6s to 7s'],
      },
      {
        capability: 'storage',
        change: spec => {
          spec.limits.setsPerSecond.value = 5
        },
        wanted: ['sets.perSecond decreased from 10 to 5'],
      },
      {
        capability: 'storage',
        change: spec => {
          delete spec.buckets.sets.perSecond
          spec.buckets.sets.refillEvery = 'storageWriteEvery'
        },
        wanted: ['sets.refill changed from perSecond to refillEvery'],
      },
      // Each part that allows fewer is a line of its own.
      {
        capability: 'notes',
        change: spec => {
          spec.limits.noteBurst.value = 9
          spec.limits.noteRefill.seconds = 7
        },
        wanted: [
          'noteWrites.burst decreased from 10 to 9',
          'noteWrites.refillEvery increased from 6s to 7s',
        ],
      },
      // The same cut made by moving a call to another bucket, or giving it one where it had none.
      {
        capability: 'notes',
        change: spec => {
          spec.buckets.slowWrites = { burst: 'noteCards', refillEvery: 'noteRefill' }
          spec.calls['notes.write'].bucket = 'slowWrites'
        },
        wanted: [
          'notes.write.bucket changed from noteWrites to slowWrites, where burst decreased ' +
            'from 10 to 8',
        ],
      },
      {
        capability: 'notes',
        change: spec => {
          spec.calls['notes.tidy'].bucket = 'noteWrites'
        },
        wanted: [
          'notes.tidy.bucket changed from none to noteWrites',
          'notes.write and notes.tidy now share noteWrites',
        ],
      },
    ]),
  )('$name', ({ capability, change, wanted }) => refused(capability, change, wanted))

  test('twoCallsThatHadABucketEachAndShareOneNowAreRefused', () => {
    // Two calls that had a bucket each and share one now each get less of it, though its values
    // are the same.
    const apart = changed('notes', spec => {
      spec.buckets.noteReads = { burst: 'noteBurst', refillEvery: 'noteRefill' }
      spec.calls['notes.list'].bucket = 'noteReads'
    })
    const withoutNotes = structuredClone(locked)
    delete withoutNotes.capabilities.notes
    assert.deepEqual(
      planShipped(
        planShipped(withoutNotes, apart).lock,
        changed(
          'notes',
          spec => {
            spec.calls['notes.list'].bucket = 'noteWrites'
          },
          apart,
        ),
      ).breaches,
      ['capabilities/notes.json: notes.list and notes.write now share noteWrites'],
    )
  })

  test('theRealNotifySpecsCutsAreRefused', () => {
    // The real notify spec's bucket, as the cuts first showed up there under "Needs review".
    const real = join(import.meta.dirname, '..')
    const realLock = readLock(readFileSync(join(real, 'wire.lock.json'), 'utf8'))
    const notify = (change: (spec: Loose) => void) => {
      const specs = loadSpecs(real)
      change(specs.specs.find(spec => spec.capability === 'notify') as Spec)
      return planShipped(realLock, specs).breaches
    }
    assert.deepEqual(
      notify(spec => {
        spec.limits.notifyBurst.value = 9
      }),
      ['capabilities/notify.json: notifications.burst decreased from 10 to 9'],
    )
    assert.deepEqual(
      notify(spec => {
        spec.limits.notifyRefill.seconds = 7
      }),
      ['capabilities/notify.json: notifications.refillEvery increased from 6s to 7s'],
    )
  })
})

test('aRateThatAllowsMoreCallsTakesTheNextRevision', () => {
  const passes = (name: string, change: (spec: Loose) => void, review: string[] = []) => {
    const plan = planShipped(locked, changed(name, change))
    assert.deepEqual(plan.breaches, [])
    const entry = plan.entries.find(each => each.name === name)
    assert.equal(entry?.to, (entry?.from ?? 0) + 1)
    assert.deepEqual(entry?.review, review)
  }
  passes('notes', spec => {
    spec.limits.noteBurst.value = 20
  })
  passes('notes', spec => {
    spec.limits.noteRefill.seconds = 3
  })
  passes('storage', spec => {
    spec.limits.setsPerSecond.value = 20
  })
  // A bucket that takes another limit of a higher value allows more too.
  passes('notes', spec => {
    spec.buckets.noteWrites.burst = 'noteTopic'
  })
  // So does a call moved to a bucket of its own that allows more, or to none of its own.
  passes('notes', spec => {
    spec.limits.fastRefill = { seconds: 3, time: 'wait' }
    spec.buckets.fastWrites = { burst: 'noteTopic', refillEvery: 'fastRefill' }
    spec.calls['notes.write'].bucket = 'fastWrites'
  })
  passes('notes', spec => {
    delete spec.calls['notes.write'].bucket
  })
})

// CI's step summary gets a heading for each thing a person should see: what's refused, the
// release table's refusals, what needs review, and a base with no lock. A run with none of them
// adds nothing.
test('theStepSummaryShowsWhatNeedsAPerson', () => {
  const review = planShipped(
    locked,
    changed('notes', spec => {
      spec.permissions['notes-read'].tier = 'permissive'
    }),
  )
  assert.equal(
    stepSummary(review.entries, review.breaches, false),
    [
      '## Wire lock: needs review',
      '',
      'Check each before this merges.',
      '',
      "- notes: the permission notes-read's tier went from standard to permissive",
      '',
    ].join('\n'),
  )
  const narrowed = planShipped(
    locked,
    changed('notes', spec => {
      spec.limits.noteBurst.value = 9
    }),
  )
  const summary = stepSummary(narrowed.entries, narrowed.breaches, true)
  assert.ok(
    summary.startsWith(
      '## Wire lock: bootstrap\n\nThe base has no `modules/protocol/wire.lock.json`, so this run ' +
        'used the reviewed seed as its base. Only the ' +
        'commit that adds the lock should see this.\n',
    ),
    summary,
  )
  assert.ok(
    summary.includes(
      '\n## Wire lock: refused\n\nNothing was written.\n\n- ' +
        'capabilities/notes.json: noteWrites.burst decreased from 10 to 9\n',
    ),
    summary,
  )
  assert.ok(!summary.includes('needs review'), summary)
  const quiet = planShipped(locked, fresh())
  assert.equal(stepSummary(quiet.entries, quiet.breaches, false), '')
  assert.equal(
    stepSummary(quiet.entries, quiet.breaches, false, ['releases.json: the row for 1.8.0 is gone']),
    [
      '## Release table: refused',
      '',
      'Nothing was written.',
      '',
      '- releases.json: the row for 1.8.0 is gone',
      '',
    ].join('\n'),
  )
})

// Saved grants can already hold as many targets as a permission allowed, so a lower limit would
// break them, while a higher one only allows more.
test('aLowerTargetLimitIsRefused', () => {
  refused(
    'slack',
    spec => {
      spec.permissions['slack-read'].target.most = 10
    },
    [
      "the permission slack-read's target went down from 20 to 10 channels; saved grants need a " +
        'migration',
    ],
  )
  const plan = planShipped(
    locked,
    changed('slack', spec => {
      spec.permissions['slack-read'].target.most = 30
    }),
  )
  assert.deepEqual(plan.breaches, [])
  assert.equal(plan.lock.capabilities.slack.revision, 2)
  assert.deepEqual(plan.entries.find(entry => entry.name === 'slack')?.review, [])
})

// A module may handle each value an answer's enum had and nothing else, so an enum an answer can
// give, however deep, gains no value.
test('aNewValueInAnEnumAnAnswerGivesIsRefused', () => {
  // NoteState is Note's state, and notes.list answers a list of Note.
  refused(
    'notes',
    spec => {
      spec.enums.NoteState.push('archived')
    },
    [
      'the enum NoteState gained the value archived, which an answer can give, so an installed ' +
        "module could meet a value it doesn't know",
    ],
  )

  // SlackPage holds a list of SlackMessage, so an enum on a message is two types and a list down
  // from slack.history's answer.
  const withKind = changed('slack', spec => {
    spec.enums = { MessageKind: ['plain', 'bot'] }
    spec.types.SlackMessage.fields.kind = 'MessageKind'
  })
  const base = planShipped(locked, withKind).lock
  assert.deepEqual(
    planShipped(
      base,
      changed(
        'slack',
        spec => {
          spec.enums.MessageKind.push('huddle')
        },
        withKind,
      ),
    ).breaches,
    [
      'capabilities/slack.json: the enum MessageKind gained the value huddle, which an answer ' +
        "can give, so an installed module could meet a value it doesn't know",
    ],
  )
})

// A Bifrost from before the value turns down a call that sends it, and a module can't ask which
// values one takes, as it can for an arg, so what's new has to come as an arg of its own. An enum
// only args take keeps the values it had once a release has it, however the arg names it.
test('aNewValueInAnEnumAnArgTakesIsRefused', () => {
  const line = (name: string) =>
    `the enum ${name} gained the value away, which an arg takes, so an older Bifrost would turn ` +
    'down a call that sends it. Add an optional arg for it instead, as a module can ask for that'
  const gains = (add: (spec: Loose) => void) => {
    const withMood = changed('notes', spec => {
      spec.enums.NoteMood = ['calm', 'busy']
      add(spec)
    })
    const base = planShipped(locked, withMood).lock
    const wider = changed('notes', spec => spec.enums.NoteMood.push('away'), withMood)
    return { shipped: planShipped(base, wider), unreleased: planLock(base, wider, nothingReleased) }
  }
  const direct = gains(spec => {
    spec.calls['notes.write'].args.mood = { type: 'NoteMood', optional: true }
  })
  assert.deepEqual(direct.shipped.breaches, [`capabilities/notes.json: ${line('NoteMood')}`])
  // Before a release only a person has to look at it.
  assert.deepEqual(direct.unreleased.breaches, [])
  assert.deepEqual(direct.unreleased.entries.find(entry => entry.name === 'notes')?.review, [
    `unreleased: ${line('NoteMood')}`,
  ])
  const listed = gains(spec => {
    spec.calls['notes.write'].args.moods = { list: 'NoteMood', most: 3, optional: true }
  })
  assert.deepEqual(listed.shipped.breaches, [`capabilities/notes.json: ${line('NoteMood')}`])
  // One an answer gives as well is refused once, for the answer.
  const both = gains(spec => {
    spec.calls['notes.write'].args.mood = { type: 'NoteMood', optional: true }
    spec.types.Note.fields.mood = 'NoteMood'
  })
  assert.equal(both.shipped.breaches.length, 1)
  assert.match(both.shipped.breaches[0], /which an answer can give/)
  // One nothing names yet can still take more.
  assert.deepEqual(gains(() => {}).shipped.breaches, [])
})

// An answer reaches an enum through a nullable, a map's values or a oneOf's types as well as
// through a type or a list, and each way on its own makes it an enum an answer gives, so it can't
// gain a value. Nothing but slack.user's nullable answer reaches SlackUser, only a map in
// SlackPage reaches Reaction, and nothing but notes.tidy's oneOf answer reaches NoteText.
test('anAnswerReachesAnEnumThroughANullableAMapOrAOneOf', () => {
  const gains = (name: string, add: (spec: Loose) => void, enumName: string, value: string) => {
    const withEnum = changed(name, add)
    const base = planShipped(locked, withEnum).lock
    assert.deepEqual(
      planShipped(
        base,
        changed(
          name,
          spec => {
            spec.enums[enumName].push(value)
          },
          withEnum,
        ),
      ).breaches,
      [
        `capabilities/${name}.json: the enum ${enumName} gained the value ` +
          `${value}, which an answer can give, so an installed module could meet a value it ` +
          "doesn't know",
      ],
    )
  }
  gains(
    'slack',
    spec => {
      spec.enums = { UserKind: ['person', 'bot'] }
      spec.types.SlackUser.fields.kind = 'UserKind'
    },
    'UserKind',
    'app',
  )
  gains(
    'slack',
    spec => {
      spec.enums = { Reaction: ['seen', 'done'] }
      spec.types.SlackPage.fields.reactions = { map: { key: 'ts', value: 'Reaction' } }
    },
    'Reaction',
    'later',
  )
  gains(
    'notes',
    spec => {
      spec.enums.Tone = ['plain', 'formal']
      spec.types.NoteText.fields.tone = 'Tone'
    },
    'Tone',
    'casual',
  )
})

// A change to a policy that was already there takes the next revision like any other, and each
// one is listed for a person to review, as it can change what a user allowed or what a call does
// without changing what a module sends or reads.
test('aPolicyChangeTakesTheNextRevisionAndNeedsReview', () => {
  const review = (name: string, change: (spec: Loose) => void, wanted: string[]) => {
    const plan = planShipped(locked, changed(name, change))
    assert.deepEqual(plan.breaches, [])
    const entry = plan.entries.find(each => each.name === name)
    assert.equal(entry?.to, (entry?.from ?? 0) + 1)
    assert.deepEqual(entry?.review, wanted)
  }
  review(
    'notes',
    spec => {
      spec.permissions['notes-read'].tier = 'permissive'
    },
    ["the permission notes-read's tier went from standard to permissive"],
  )
  review(
    'storage',
    spec => {
      delete spec.calls['storage.get'].filterAnswer
    },
    ["storage.get's answer goes through the secret filter now"],
  )
  review(
    'notes',
    spec => {
      delete spec.calls['notes.list'].fit
    },
    ["notes.list's answer is cut to fit by nothing now, not notes"],
  )
  review(
    'storage',
    spec => {
      spec.limits.storageWriteMost.seconds = 12
    },
    ['the limit storageWriteMost went from 16s to 12s'],
  )
  // A reviewOnly limit can change in any way, and become one modules count on, with a review.
  review(
    'storage',
    spec => {
      spec.limits.storageWriteEvery = { seconds: 2, time: 'allowed', reviewOnly: true }
    },
    ['the limit storageWriteEvery went from 1s to 2s, and is a time allowed now'],
  )
  review(
    'storage',
    spec => {
      delete spec.limits.storageWriteStep.reviewOnly
    },
    ['the limit storageWriteStep is something installed modules count on now'],
  )
  // A cap an arg names is the arg's to widen, which needs no review.
  review(
    'slack',
    spec => {
      spec.limits.slackHistory.range = [1, 100]
    },
    [],
  )
})

// What an older Bifrost would refuse, or do differently, with nothing to tell a module so: an arg
// that takes more, unless it's by a limit the module can read, and an optional arg that gains a
// default. They're allowed, with a line each.
describe('aCallAnOlderBifrostTakesLessOfNeedsReview', () => {
  const turnedDown = ', so an older Bifrost turns down a call that uses it'
  const rows: [string, string, (spec: Loose) => void, string[]][] = [
    [
      'aLineBreak',
      'notes',
      s => {
        s.calls['notes.write'].args.title.lines = '\n'
      },
      [`notes.write's arg title takes more than it did${turnedDown}`],
    ],
    [
      'null',
      'slack',
      s => {
        s.calls['slack.thread'].args.ts = { nullable: 'ts' }
      },
      [`slack.thread's arg ts takes more than it did${turnedDown}`],
    ],
    [
      'aLimitOnlyBifrostKnows',
      'notes',
      s => {
        s.limits.noteCards.value = 12
      },
      [`notes.write's arg cards takes more than it did${turnedDown}`],
    ],
    [
      'aLimitAModuleReads',
      'notes',
      s => {
        s.limits.noteTitle.value = 100
      },
      [],
    ],
    [
      'aFieldOnlyArgsHave',
      'notes',
      s => {
        s.types.NoteCard.fields.label = { nullable: { text: 'noteLabel' } }
      },
      [`NoteCard's field label takes more than it did${turnedDown}`],
    ],
    [
      'anArgThatCanBeLeftOut',
      'notes',
      s => {
        s.calls['notes.write'].args.title.default = 'Untitled'
      },
      ["notes.write's arg title can be left out now"],
    ],
    [
      'aNewDefault',
      'notes',
      s => {
        s.calls['notes.write'].args.parent = { format: 'noteId', default: 'N000001' }
      },
      ["notes.write's arg parent has a default now"],
    ],
    [
      'aNewArg',
      'notes',
      s => {
        s.calls['notes.write'].args.pinned = { type: 'bool', default: false }
        s.calls['notes.write'].client = 'write(title, body, { cards, parent, topic, pinned })'
      },
      [],
    ],
  ]
  test.each(rows)('%s', (_kind, name, change, wanted) => {
    const plan = planShipped(locked, changed(name, change))
    assert.deepEqual(plan.breaches, [])
    assert.deepEqual(plan.entries.find(each => each.name === name)?.review, wanted)
  })
})

// A manifest over a cap is a later Bifrost's to one that has the old cap, so raising any of them is
// listed, as a person has to see that a module over the old one says so in requires, and so is
// lowering a minimum, as nothing in requires helps a module under the old one. These are the
// real specs, as the caps are only worth anything if the ones a manifest is held to are marked.
describe('aManifestCapThatMovedNeedsReview', () => {
  const real = loadSpecs(join(import.meta.dirname, '..'))
  const base = planLock(locked, real, nothingReleased).lock
  const raise = (change: (specs: Specs) => void) => {
    const specs = structuredClone(real)
    change(specs)
    const plan = planLock(base, specs, nothingReleased)
    assert.deepEqual(plan.breaches, [])
    return plan.entries.flatMap(each => each.review.map(line => `${each.name}: ${line}`))
  }
  const limitOf = (specs: Specs, name: string): Loose =>
    [specs.core, ...specs.specs].flatMap(each => (each.limits as Loose)[name] ?? [])[0]
  const already = raise(() => {})
  const revision =
    ", and some capability has to take a new revision with it, as requires can't name core"
  const malformed = ', and every older Bifrost calls that malformed, whatever the module requires'
  const rows: [string, (specs: Specs) => void, string][] = [
    [
      'noPanels',
      specs => {
        limitOf(specs, 'manifestPanels').range[0] = 0
      },
      `core: a manifest can go lower: manifestPanels went from 1\u20138 to 0\u20138${malformed}`,
    ],
    [
      'noDailyCap',
      specs => {
        limitOf(specs, 'dailyCapRange').range[0] = 0
      },
      `jobs: a manifest can go lower: dailyCapRange went from 1\u2013500 to 0\u2013500${malformed}`,
    ],
    [
      'panels',
      specs => {
        limitOf(specs, 'manifestPanels').range[1] = 12
      },
      `core: a manifest can hold more: manifestPanels went from 1\u20138 to 1\u201312${revision}`,
    ],
    [
      'panelsWithTheMarkTakenAway',
      specs => {
        limitOf(specs, 'manifestPanels').range[1] = 12
        delete limitOf(specs, 'manifestPanels').manifest
      },
      `core: a manifest can hold more: manifestPanels went from 1\u20138 to 1\u201312${revision}`,
    ],
    [
      'name',
      specs => {
        limitOf(specs, 'manifestName').range[1] = 60
      },
      'core: a manifest can hold longer text: manifestName went from 1\u201340 to ' +
        `1\u201360${malformed}`,
    ],
    [
      'model',
      specs => {
        const jobs = specs.specs.find(each => each.capability === 'jobs') as Spec
        jobs.enums.JobModel.push('fable')
      },
      'jobs: a manifest can hold more: JobModel gained the value fable',
    ],
    [
      'modelWithTheMarkTakenAway',
      specs => {
        const jobs = specs.specs.find(each => each.capability === 'jobs') as Spec
        jobs.enums.JobModel.push('fable')
        jobs.manifestEnums = []
      },
      'jobs: a manifest can hold more: JobModel gained the value fable',
    ],
    [
      'permissions',
      specs => {
        limitOf(specs, 'manifestPermissions').value = 40
      },
      `core: a manifest can hold more: manifestPermissions went from 32 to 40${revision}`,
    ],
    [
      'requires',
      specs => {
        limitOf(specs, 'manifestRequires').value = 33
      },
      `core: a manifest can hold more: manifestRequires went from 32 to 33${revision}`,
    ],
    [
      'hosts',
      specs => {
        const links = specs.specs.find(each => each.capability === 'links') as Loose
        links.permissions['open-links'].target.most = 12
      },
      "links: a manifest can hold more: open-links's hosts went from 10 to 12",
    ],
    [
      'dailyCap',
      specs => {
        limitOf(specs, 'dailyCapRange').range[1] = 1000
      },
      'jobs: a manifest can hold more: dailyCapRange went from 1\u2013500 to 1\u20131000',
    ],
  ]
  // The lock has an enum's mark as it has a limit's, so taking it away is a change like any other.
  test('takingAnEnumsMarkAwayTakesARevision', () => {
    const specs = structuredClone(real)
    const jobs = specs.specs.find(each => each.capability === 'jobs') as Spec
    jobs.manifestEnums = []
    const { jobs: marked } = base.capabilities
    const { jobs: plain } = planLock(base, specs, nothingReleased).lock.capabilities
    assert.deepEqual(marked.policy.manifestEnums, ['JobModel'])
    assert.equal(plain.policy.manifestEnums, undefined)
    assert.equal(plain.revision, marked.revision + 1)
  })
  test.each(rows)('%s', (_name, change, line) => {
    assert.deepEqual(
      raise(change).filter(each => !already.includes(each)),
      [line],
    )
  })
})

// What a manifest can hold is remembered once a release has shipped it, so an installed module
// whose manifest was right then never stops being right: each length and each model stays, and a
// new model takes a revision of jobs for the module that names it to require.
describe('whatAManifestCouldHoldAtAReleaseItStillCan', () => {
  const real = loadSpecs(join(import.meta.dirname, '..'))
  const base = planLock(locked, real, nothingReleased).lock
  const after = (change: (core: Loose, jobs: Spec) => void) => {
    const specs = structuredClone(real)
    change(specs.core, specs.specs.find(each => each.capability === 'jobs') as Spec)
    return planShipped(base, specs)
  }
  test.each([
    ['manifestID', 39],
    ['manifestName', 30],
    ['manifestPanelID', 20],
    ['manifestReason', 150],
  ])('%s', (name, most) => {
    const { breaches } = after(core => {
      core.limits[name].range[1] = most
    })
    assert.deepEqual(breaches, [`core.json: the limit ${name} allows less than it did`])
  })
  test('aModelThatGoes', () => {
    const { breaches } = after((_, jobs) => {
      jobs.enums.JobModel = jobs.enums.JobModel.filter(model => model !== 'sonnet')
    })
    assert.deepEqual(breaches, ['capabilities/jobs.json: the enum JobModel lost the value sonnet'])
  })
  test('aModelThatComes', () => {
    const plan = after((_, jobs) => jobs.enums.JobModel.push('fable'))
    assert.deepEqual(plan.breaches, [])
    const from = base.capabilities.jobs.revision
    assert.equal(plan.lock.capabilities.jobs.revision, from + 1)
    assert.equal(plan.lock.capabilities.jobs.introduced.enums.JobModel.fable, from + 1)
  })
})

// A target is what a saved grant holds, so anything about it but a higher limit changes what the
// grants already saved mean, and needs a migration of its own first.
test('aTargetThatChangesOtherThanByAHigherLimitIsRefused', () => {
  const migration = 'saved grants need a migration'
  refused(
    'slack',
    spec => {
      spec.permissions['slack-read'].target.chosenBy = 'manifest'
    },
    [`the permission slack-read's target changed its chosenBy; ${migration}`],
  )
  refused(
    'slack',
    spec => {
      spec.permissions['slack-read'].target.kind = 'conversations'
      spec.permissions['slack-read'].target.most = 10
    },
    [
      `the permission slack-read's target changed its kind; ${migration}`,
      `the permission slack-read's target went down from 20 to 10 conversations; ${migration}`,
    ],
  )
  refused(
    'slack',
    spec => {
      delete spec.permissions['slack-read'].target
    },
    [`the permission slack-read lost its target; ${migration}`],
  )
  refused(
    'board',
    spec => {
      spec.permissions['board-read'].target = { kind: 'hosts', most: 3, chosenBy: 'manifest' }
    },
    [`the permission board-read gained a target; ${migration}`],
  )
})

// The router checks a call's target against what the user chose, so an arg that had one keeps it,
// whatever the arg turns into and whatever reason it gives.
describe('anArgKeepsTheTargetItHad', () => {
  const lost = "slack.history's arg channel lost its target, slack-read, which can't be taken away"
  const moved = "slack.history's arg channel's target moved from slack-read to slack-write"
  test.each<{ how: string; channel: Loose; wanted: string[] }>([
    { how: 'the key goes', channel: { format: 'channel' }, wanted: [lost] },
    { how: 'the arg is a bare name', channel: 'channel', wanted: [lost] },
    { how: "it's null", channel: { format: 'channel', target: null }, wanted: [lost] },
    {
      how: "it's null with a reason",
      channel: { format: 'channel', target: null, whyNoTarget: 'It reads nothing.' },
      wanted: [lost],
    },
    { how: 'the arg takes any string now', channel: 'string', wanted: [lost] },
    {
      how: 'the arg is optional now',
      channel: { format: 'channel', optional: true },
      wanted: [lost],
    },
    {
      how: 'the arg is a list now',
      channel: { list: 'channel', most: 3 },
      wanted: [lost, "slack.history's arg channel takes less than it did"],
    },
    { how: 'it moves', channel: { format: 'channel', target: 'slack-write' }, wanted: [moved] },
  ])('when $how', ({ channel, wanted }) => {
    refused(
      'slack',
      spec => {
        spec.calls['slack.history'].args.channel = channel
      },
      wanted,
    )
  })
})

// A new arg can skip its permission's target only with a reason, which the lock keeps, so the diff
// shows it, and the plan lists it for a person, in a new capability too.
test('aNewArgThatSkipsItsTargetNeedsReview', () => {
  const reason = 'The name is the same in every channel.'
  const line = `slack.user's arg at skips slack-read's target: ${reason}`
  const withReason = (whyNoTarget: Loose) =>
    changed('slack', spec => {
      spec.calls['slack.user'].args.at = {
        format: 'channel',
        optional: true,
        target: null,
        whyNoTarget,
      }
    })
  const slackEntry = (entries: EntryPlan[]) => entries.find(entry => entry.name === 'slack')
  const plan = planShipped(locked, withReason(reason))
  assert.deepEqual(plan.breaches, [])
  assert.deepEqual(slackEntry(plan.entries)?.review, [line])
  assert.ok(summaryLines(plan.entries).includes(`  slack: ${line}`))
  assert.ok(stepSummary(plan.entries, plan.breaches, false).includes(`- slack: ${line}\n`))
  assert.deepEqual(plan.lock.capabilities.slack.policy.calls['slack.user'].whyNoTarget, {
    at: reason,
  })
  assert.deepEqual(readLock(lockText(plan.lock)), {
    generatedBy: plan.lock.generatedBy,
    ...plan.lock,
  })
  // The same reason over several lines is the same reason, and once it's in the base it's been
  // reviewed, until its words change.
  const base = plan.lock
  const again = planShipped(base, withReason(['The name is the same', 'in every channel.']))
  assert.equal(lockText(again.lock), lockText(base))
  assert.deepEqual(slackEntry(again.entries)?.review, [])
  const reworded = planShipped(base, withReason('Names are public.'))
  assert.equal(slackEntry(reworded.entries)?.to, base.capabilities.slack.revision + 1)
  assert.deepEqual(slackEntry(reworded.entries)?.review, [
    "slack.user's arg at skips slack-read's target: Names are public.",
  ])

  const without = structuredClone(locked)
  delete without.capabilities.slack
  const isNew = planShipped(without, withReason(reason))
  assert.deepEqual(slackEntry(isNew.entries)?.review, [line])
})

// A call that needs no permission, or one with no target, has nothing to hold its channel to, so
// the line names the permission that targets it and says the call goes without that too.
test('anArgNothingChecksNeedsReviewWhateverItsCallNeeds', () => {
  const reason = 'It reads nothing.'
  const channel = { format: 'channel', target: null, whyNoTarget: reason }
  const plan = planShipped(
    locked,
    changed('slack', spec => {
      for (const call of Object.values<Loose>(spec.calls)) call.permission = 'slack-read'
      spec.permissions['slack-names'] = {
        tier: 'standard',
        approved: '2026-12-09',
        title: 'Read names',
      }
      const { sample: _, ...history } = spec.calls['slack.history']
      const args = { channel }
      const peek = { ...history, client: 'peek(channel)', permission: null, args }
      const channels = { list: 'channel', most: 3, target: null, whyNoTarget: reason }
      const names = { client: 'names(channels)', permission: 'slack-names', args: { channels } }
      spec.calls['slack.peek'] = peek
      spec.calls['slack.names'] = { ...peek, ...names }
    }),
  )
  assert.deepEqual(plan.breaches, [])
  const without = (arg: string) =>
    `${arg} skips slack-read's target, and its call doesn't need slack-read: ${reason}`
  assert.deepEqual(plan.entries.find(entry => entry.name === 'slack')?.review, [
    without("slack.peek's arg channel"),
    without("slack.names's arg channels"),
  ])
})

// The real specs' own limits, as each one means it, planned against the real lock: what the
// reviews that found them tried, and the same changes the other way, which allow more and pass.
test('aLimitThatAllowsLessIsRefusedTheWayItMeansIt', () => {
  const real = join(import.meta.dirname, '..')
  const realLock = readLock(readFileSync(join(real, 'wire.lock.json'), 'utf8'))
  const plan = (name: string, change: (spec: Loose) => void) => {
    const specs = loadSpecs(real)
    change(specs.specs.find(spec => spec.capability === name) as Spec)
    return planShipped(realLock, specs)
  }
  const cut = (name: string, change: (spec: Loose) => void, wanted: string) =>
    assert.deepEqual(plan(name, change).breaches, [`capabilities/${name}.json: ${wanted}`])
  const outside = 'saved values outside it stop loading'
  cut(
    'jobs',
    spec => {
      spec.limits.dailyCapRange.range = [1, 400]
    },
    `the limit dailyCapRange narrowed from 1\u2013500 to 1\u2013400; ${outside}`,
  )
  cut(
    'jobs',
    spec => {
      spec.limits.dailyCapRange.range = [2, 500]
    },
    `the limit dailyCapRange narrowed from 1\u2013500 to 2\u2013500; ${outside}`,
  )
  cut(
    'jobs',
    spec => {
      spec.limits.dailyCapInAllRange.range = [1, 800]
    },
    `the limit dailyCapInAllRange narrowed from 1\u20131000 to 1\u2013800; ${outside}`,
  )
  cut(
    'storage',
    spec => {
      spec.limits.storageBytes.value = 524288
    },
    'the limit storageBytes went down from 1 MiB to 512 KiB',
  )
  // A new arg that names the limit in the same change doesn't take it out of the comparison, or
  // a cut could hide behind it.
  cut(
    'storage',
    spec => {
      spec.limits.storageBytes.value = 1000
      spec.calls['storage.set'].args.note = { text: 'storageBytes', optional: true }
    },
    'the limit storageBytes went down from 1 MiB to 1,000 bytes',
  )
  cut(
    'jobs',
    spec => {
      spec.limits.dailyCapRange.range = [1, 400]
      spec.calls['llm.job'].args.cap = { int: 'dailyCapRange', optional: true }
    },
    `the limit dailyCapRange narrowed from 1\u2013500 to 1\u2013400; ${outside}`,
  )
  cut(
    'storage',
    spec => {
      delete spec.limits.storageBytes.unit
      spec.calls['storage.set'].args.note = { text: 'storageBytes', optional: true }
    },
    'the limit storageBytes changed from a value in bytes to a value',
  )
  cut(
    'jobs',
    spec => {
      spec.limits.jobWait.seconds = 300
    },
    'the limit jobWait went down from 600s to 300s',
  )
  cut(
    'jobs',
    spec => {
      spec.limits.jobsInAll.value = 1
    },
    'the limit jobsInAll went down from 2 to 1',
  )
  cut(
    'discuss',
    spec => {
      spec.limits.discussCooldown.seconds = 10
    },
    'the limit discussCooldown went up from 5s to 10s',
  )
  // Bifrost hides the Discuss sessions whose ids it remembers from modules, so remembering fewer
  // could show a module one it had hidden.
  cut(
    'discuss',
    spec => {
      spec.limits.discussSessions.value = 500
    },
    'the limit discussSessions went down from 1000 to 500',
  )
  cut(
    'slack',
    spec => {
      spec.permissions['slack-read'].target.chosenBy = 'manifest'
    },
    "the permission slack-read's target changed its chosenBy; saved grants need a migration",
  )
  // A change of kind, unit or time, or a limit that's only for review now, can't be compared, so
  // it's refused whatever the number does.
  cut(
    'jobs',
    spec => {
      spec.limits.jobRun = { value: 600 }
    },
    'the limit jobRun changed from a time allowed to a value',
  )
  cut(
    'storage',
    spec => {
      delete spec.limits.storageBytes.unit
    },
    'the limit storageBytes changed from a value in bytes to a value',
  )
  cut(
    'discuss',
    spec => {
      spec.limits.discussCooldown.time = 'allowed'
    },
    'the limit discussCooldown changed from a wait to a time allowed',
  )
  cut(
    'jobs',
    spec => {
      spec.limits.jobsPerModule.reviewOnly = true
    },
    'the limit jobsPerModule became reviewOnly',
  )
  // A limit modules count on that goes is refused, and so is one renamed, as nothing maps the old
  // name to the new: the review that found it renamed storageBytes while halving it.
  cut(
    'storage',
    spec => {
      delete spec.limits.storageBytes
    },
    'the limit storageBytes is gone',
  )
  cut(
    'storage',
    spec => {
      spec.limits.storageByteLimit = { ...spec.limits.storageBytes, value: 524288 }
      delete spec.limits.storageBytes
    },
    'the limit storageBytes is gone',
  )

  // The other way each allows more, which takes the next revision with nothing to review, unless
  // it's a cap a manifest is held to.
  const widens = (name: string, change: (spec: Loose) => void, review: string[] = []) => {
    const result = plan(name, change)
    assert.deepEqual(result.breaches, [])
    const entry = result.entries.find(each => each.name === name)
    assert.equal(entry?.to, (entry?.from ?? 0) + 1)
    assert.deepEqual(entry?.review, review)
  }
  widens(
    'jobs',
    spec => {
      spec.limits.dailyCapRange.range = [1, 600]
    },
    ['a manifest can hold more: dailyCapRange went from 1\u2013500 to 1\u2013600'],
  )
  widens('storage', spec => {
    spec.limits.storageBytes.value = 2097152
  })
  widens('jobs', spec => {
    spec.limits.jobWait.seconds = 900
  })
  widens('discuss', spec => {
    spec.limits.discussCooldown.seconds = 3
  })
  widens('discuss', spec => {
    spec.limits.discussSessions.value = 2000
  })
  // A default a user can change, or when storage writes to disk, is only for review, whichever
  // way it goes, and that's so when one goes, too.
  const reviewed = (name: string, change: (spec: Loose) => void, wanted: string[]) => {
    const result = plan(name, change)
    assert.deepEqual(result.breaches, [])
    assert.deepEqual(result.entries.find(each => each.name === name)?.review, wanted)
  }
  reviewed(
    'jobs',
    spec => {
      spec.limits.dailyCap.value = 40
    },
    ['the limit dailyCap went from 50 to 40'],
  )
  reviewed(
    'storage',
    spec => {
      delete spec.limits.storageWriteStep
    },
    ['the limit storageWriteStep is gone'],
  )
})

// The revision summary says what a change did where the comparison data says it directly, a limit
// that went up, down, wider or narrower, a rate part, a target that allows more, or an arg or a
// field that takes more, and falls back to a general line where nothing is at hand.
test('theSummarySaysWhatChanged', () => {
  const real = join(import.meta.dirname, '..')
  const realLock = readLock(readFileSync(join(real, 'wire.lock.json'), 'utf8'))
  const inReal = (name: string, change: (spec: Loose) => void) => {
    const specs = loadSpecs(real)
    change(specs.specs.find(spec => spec.capability === name) as Spec)
    const result = planShipped(realLock, specs)
    assert.deepEqual(result.breaches, [])
    return result.entries.find(entry => entry.name === name)?.changes
  }

  // A size, a range, a time allowed, a wait that got shorter and a value, each by its own way.
  assert.deepEqual(
    inReal('storage', spec => {
      spec.limits.storageBytes.value = 2097152
    }),
    ['storageBytes increased from 1 MiB to 2 MiB'],
  )
  assert.deepEqual(
    inReal('jobs', spec => {
      spec.limits.dailyCapRange.range = [1, 1000]
    }),
    ['dailyCapRange expanded from 1\u2013500 to 1\u20131000'],
  )
  assert.deepEqual(
    inReal('jobs', spec => {
      spec.limits.jobWait.seconds = 900
    }),
    ['jobWait increased from 600s to 900s'],
  )
  assert.deepEqual(
    inReal('discuss', spec => {
      spec.limits.discussCooldown.seconds = 3
    }),
    ['discussCooldown decreased from 5s to 3s'],
  )
  assert.deepEqual(
    inReal('discuss', spec => {
      spec.limits.discussSessions.value = 2000
    }),
    ['discussSessions increased from 1000 to 2000'],
  )
  // A size that isn't a round unit keeps its exact bytes.
  assert.deepEqual(
    inReal('storage', spec => {
      spec.limits.storageBytes.value = 1500000
    }),
    ['storageBytes increased from 1 MiB to 1,500,000 bytes'],
  )

  // A rate by its bucket and part, as the refusals say it.
  assert.deepEqual(
    inReal('notify', spec => {
      spec.limits.notifyBurst.value = 12
      spec.limits.notifyRefill.seconds = 5
    }),
    [
      'notifications.burst increased from 10 to 12',
      'notifications.refillEvery decreased from 6s to 5s',
    ],
  )

  // A target that allows more, an arg that takes more and a field that does.
  assert.deepEqual(
    changesOf('slack', spec => {
      spec.permissions['slack-read'].target.most = 30
    }),
    ['slack-read.target.most increased from 20 to 30'],
  )
  assert.deepEqual(
    changesOf('notes', spec => {
      spec.calls['notes.write'].args.body.lines = '\n\t\r'
    }),
    ["notes.write's arg body takes more than it did"],
  )
  assert.deepEqual(
    changesOf('notes', spec => {
      spec.types.NoteCard.fields.label = 'string'
    }),
    ["NoteCard's field label takes more than it did"],
  )

  // The summary puts each under its name line, and says so when nothing is at hand, as for a new
  // format, which no module can name.
  const lines = summaryLines(
    planShipped(
      locked,
      changed(
        'storage',
        spec => {
          spec.limits.storageBytes.value = 2097152
        },
        changed('notes', spec => {
          spec.formats.spare = 'S[0-9]'
        }),
      ),
    ).entries,
  )
  assert.deepEqual(lines, [
    'storage 1 -> 2',
    '  storageBytes increased from 1 MiB to 2 MiB',
    'notes 2 -> 3',
    '  Existing contract updated.',
    'Unchanged: core at 1, slack at 1, board at 1',
  ])
})

// Every line that prints a limit uses one formatter: seconds as 6s, a size the way the docs write
// it with exact bytes when it isn't a round unit, a range with an en dash, and a unit only where
// the limit has one.
test('aLimitReadsTheSameInEveryLine', () => {
  assert.equal(limitText({ seconds: 6, time: 'wait' }), '6s')
  assert.equal(limitText({ seconds: 600, time: 'allowed' }), '600s')
  assert.equal(limitText({ value: 1048576, unit: 'bytes' }), '1 MiB')
  assert.equal(limitText({ value: 65536, unit: 'bytes' }), '64 KiB')
  assert.equal(limitText({ value: 1500000, unit: 'bytes' }), '1,500,000 bytes')
  assert.equal(limitText({ value: 1000 }), '1000')
  assert.equal(limitText({ range: [1, 500] }), '1\u2013500')
  assert.equal(limitText({ range: [1024, 4096], unit: 'bytes' }), '1 KiB\u20134 KiB')
})

test('theSecretFilterIsInTheFingerprint', () => {
  const specs = changed('storage', spec => {
    delete spec.calls['storage.get'].filterAnswer
  })
  assert.notEqual(fingerprint(specs.specs[0], specs.core), locked.capabilities.storage.sha256)
})

test('aSpecThatGoesIsRefused', () => {
  const specs = structuredClone(fresh())
  specs.specs = specs.specs.filter(spec => spec.capability !== 'board')
  specs.core.capabilities = specs.core.capabilities.filter(name => name !== 'board')
  assert.deepEqual(planShipped(locked, specs).breaches, ['core.json: the capability board is gone'])
})

// A copy of the specs with core.json changed.
function coreChanged(change: (core: Loose) => void, from: Specs = fresh()): Specs {
  const specs = structuredClone(from)
  change(specs.core)
  return specs
}

// Each narrowing of the core is refused, planned against the lock the from specs make.
function coreRefused(change: (core: Loose) => void, wanted: string[], from = fresh()) {
  const base = planShipped(locked, from).lock
  assert.deepEqual(
    planShipped(base, coreChanged(change, from)).breaches,
    wanted.map(line => `core.json: ${line}`),
  )
}

test('aCoreCodeThatGoesIsRefused', () => {
  coreRefused(
    core => {
      delete core.refusals['too-fast']
    },
    ['the refusal too-fast is gone'],
  )
  coreRefused(
    core => {
      core.hostRefusals = core.hostRefusals.filter((code: string) => code !== 'bad-call')
    },
    ["the host's refusal bad-call is gone"],
  )
})

// Every module's calls run under the core's bucket, so a lower cap on them breaks a module that
// was fine with the old one.
test('aCoreLimitThatGoesOrDropsIsRefused', () => {
  coreRefused(
    core => {
      core.limits.callsPerSecond.value = 5
    },
    [
      'the limit callsPerSecond allows less than it did',
      'the bucket calls allows less than it did',
    ],
  )
  coreRefused(
    core => {
      delete core.limits.callBurst
      core.limits.bigBurst = { value: 200 }
      core.buckets.calls.burst = 'bigBurst'
    },
    ['the limit callBurst is gone'],
  )
})

test('aCoreBucketThatGoesOrAllowsLessIsRefused', () => {
  coreRefused(
    core => {
      delete core.buckets.calls
    },
    ['the bucket calls is gone'],
  )
  // A bucket that takes from a lower limit allows less, though no limit it named changed.
  coreRefused(
    core => {
      core.limits.slowCalls = { value: 5 }
      core.buckets.calls.perSecond = 'slowCalls'
    },
    ['the bucket calls allows less than it did'],
  )
  coreRefused(
    core => {
      core.limits.callWait = { seconds: 1, time: 'wait' }
      delete core.buckets.calls.perSecond
      core.buckets.calls.refillEvery = 'callWait'
    },
    ['the bucket calls allows less than it did'],
  )
})

test('aCoreRangeOrWaitThatAllowsLessIsRefused', () => {
  const from = coreChanged(core => {
    core.limits.callSize = { range: [1, 100] }
    core.limits.callWait = { seconds: 2, time: 'wait' }
    core.buckets.waits = { burst: 'callBurst', refillEvery: 'callWait' }
  })
  coreRefused(
    core => {
      core.limits.callSize.range = [1, 50]
    },
    ['the limit callSize allows less than it did'],
    from,
  )
  coreRefused(
    core => {
      core.limits.callWait.seconds = 4
    },
    ['the limit callWait allows less than it did', 'the bucket waits allows less than it did'],
    from,
  )
  // A wider range and a shorter wait only allow more, so they go on to the next revision.
  const base = planShipped(locked, from).lock
  const plan = planShipped(
    base,
    coreChanged(core => {
      core.limits.callSize.range = [0, 200]
      core.limits.callWait.seconds = 1
    }, from),
  )
  assert.deepEqual(plan.breaches, [])
  assert.equal(plan.lock.core.revision, base.core.revision + 1)
})

test('aCoreChangeThatAllowsMoreTakesTheNextRevision', () => {
  const changes: ((core: Loose) => void)[] = [
    core => {
      core.limits.callsPerSecond.value = 200
    },
    core => {
      core.refusals['too-slow'] = { approved: '2026-12-16', message: 'A new code.' }
    },
    core => {
      core.hostRefusals.push('bad-host')
    },
  ]
  for (const change of changes) {
    const plan = planShipped(locked, coreChanged(change))
    assert.deepEqual(plan.breaches, [])
    assert.equal(plan.lock.core.revision, 2)
  }
  // The core's summary names the limit that moved, as a capability's does.
  const was = (locked.core.surface.limits.callsPerSecond as { value: number }).value
  assert.deepEqual(planShipped(locked, coreChanged(changes[0])).entries[0].changes, [
    `callsPerSecond increased from ${was} to 200`,
  ])
  const added = planShipped(locked, coreChanged(changes[1])).lock.core.introduced
  assert.equal(added.refusals['too-slow'], 2)
  assert.equal(added.refusals['too-fast'], 1)
})

// The order of the specs and of the codes, the caps rows and what only the docs and the Swift
// read aren't the core's wire, as the specs' own entries and the docs cover them.
test('aCoreDocOrOrderChangeLeavesItsFingerprint', () => {
  const specs = coreChanged(core => {
    core.capabilities = [...core.capabilities].reverse()
    // A spec's codes come in refusalOrder's order, which its fingerprint leaves out too.
    core.refusalOrder = [...core.refusalOrder].reverse()
    core.caps = [['Calls', 'As many as it likes']]
    core.refusals['too-fast'].approved = '2026-12-16'
    core.refusals['too-fast'].swift = 'tooQuick'
    core.refusals['not-available-yet'].table = 'Never.'
  })
  assert.equal(coreFingerprint(specs.core), locked.core.sha256)
  const plan = planShipped(locked, specs)
  assert.deepEqual(plan.breaches, [])
  assert.deepEqual(revisions(plan.lock), revisions(locked))
})

test('theSummarySaysWhatEachRevisionGets', () => {
  const lock = structuredClone(locked)
  delete lock.capabilities.board
  const specs = changed(
    'slack',
    spec => {
      spec.calls['slack.team'] = { client: 'team()', args: {}, answer: 'string', doc: ['Name.'] }
    },
    changed('notes', spec => {
      spec.limits.noteLabel.value = 60
    }),
  )
  const lines = summaryLines(
    planShipped(
      lock,
      changed(
        'storage',
        spec => {
          spec.limits.storageWriteEvery.seconds = 2
        },
        specs,
      ),
    ).entries,
  )
  assert.deepEqual(
    lines.filter(line => !line.startsWith('  + ') || !line.includes('board')),
    [
      'storage 1 -> 2',
      'notes 2 -> 3',
      '  noteLabel increased from 40 to 60',
      'slack 1 -> 2',
      '  + the call slack.team (since slack 2)',
      'board is new, at 1',
      'Unchanged: core at 1',
      'Needs review:',
      '  storage: the limit storageWriteEvery went from 1s to 2s',
    ],
  )
  assert.ok(lines.includes('  + the call board.cards (since board 1)'), lines.join('\n'))
  // A refused entry is left out, as the generator prints each breach once, by its spec file.
  const breach = planShipped(
    locked,
    changed('slack', spec => {
      delete spec.calls['slack.user']
    }),
  )
  assert.deepEqual(summaryLines(breach.entries), [
    'Unchanged: core at 1, storage at 1, notes at 2, board at 1',
  ])
  assert.deepEqual(breach.breaches, ['capabilities/slack.json: the call slack.user is gone'])
})

// A lock that's gone or broken is an error, never an empty lock, which would take any change.
test('aMissingOrBrokenLockIsAnError', () => {
  const { root, protocol } = generated()
  const path = join(protocol, 'wire.lock.json')
  const fails = (message: string) => {
    assert.throws(
      () => run(protocol, root, false, noDocs),
      (error: unknown) => error instanceof SpecError && error.message === message,
    )
  }
  rmSync(path)
  fails(
    "wire.lock.json: isn't there, so put back the committed one rather than starting a " +
      'new lock',
  )
  writeFileSync(path, '{"capabilities": ')
  assert.throws(() => run(protocol, root, true, noDocs), SpecError)
  writeFileSync(path, '{"generatedBy": "x"}')
  fails('wire.lock.json: needs to be an object with the capabilities it locks')
  const lock = JSON.parse(lockedText)
  delete lock.capabilities.notes.sha256
  writeFileSync(path, JSON.stringify(lock))
  fails('wire.lock.json: capabilities.notes.sha256: needs to be a SHA-256 in lower-case hex')
  lock.capabilities.notes = { revision: 0, sha256: locked.capabilities.notes.sha256, surface: {} }
  writeFileSync(path, JSON.stringify(lock))
  fails('wire.lock.json: capabilities.notes.revision: needs to be a whole number from 1')
  // A surface edited by hand names the member that's wrong, rather than crashing the comparison.
  lock.capabilities.notes.revision = 2
  writeFileSync(path, JSON.stringify(lock))
  fails(
    'wire.lock.json: capabilities.notes.surface.calls: needs to be an object of calls, each ' +
      'with its permission, args and answer',
  )
  const surface = JSON.parse(lockedText).capabilities.slack.surface
  delete surface.calls['slack.user'].args.id.form
  lock.capabilities.notes.surface = surface
  writeFileSync(path, JSON.stringify(lock))
  fails(
    'wire.lock.json: capabilities.notes.surface.calls: needs to be an object of calls, each ' +
      'with its permission, args and answer',
  )
  surface.calls = locked.capabilities.slack.surface.calls
  surface.refusals = 'slack-not-connected'
  writeFileSync(path, JSON.stringify(lock))
  fails('wire.lock.json: capabilities.notes.surface.refusals: needs to be a list of codes')
  surface.refusals = []
  const surfaceLimits =
    'wire.lock.json: capabilities.notes.surface.limits: needs to be an ' +
    'object of limits, each {"value": n}, {"range": [a, b]} or {"seconds": n, "time": "allowed" ' +
    'or "wait"}, with its unit'
  surface.limits = { slackHistory: { range: [1] } }
  writeFileSync(path, JSON.stringify(lock))
  fails(surfaceLimits)
  // A bare number or range is the form before a limit kept its kind and unit, which doesn't read.
  surface.limits = { slackHistory: [1, 50] }
  writeFileSync(path, JSON.stringify(lock))
  fails(surfaceLimits)
  surface.limits = { slackHistory: { range: [1, 50], reviewOnly: true } }
  writeFileSync(path, JSON.stringify(lock))
  fails(surfaceLimits)

  // A policy edited by hand names the member that's wrong too.
  const withPolicy = JSON.parse(lockedText)
  withPolicy.capabilities.slack.policy.calls['slack.history'].filterAnswer = 'yes'
  writeFileSync(path, JSON.stringify(withPolicy))
  fails(
    'wire.lock.json: capabilities.slack.policy.calls: needs to be an object of calls, each ' +
      'with its bucket, secret filter and fit, and the reason for each arg that skips its target',
  )
  withPolicy.capabilities.slack.policy = JSON.parse(lockedText).capabilities.slack.policy
  withPolicy.capabilities.slack.policy.calls['slack.user'].whyNoTarget = { id: null }
  writeFileSync(path, JSON.stringify(withPolicy))
  fails(
    'wire.lock.json: capabilities.slack.policy.calls: needs to be an object of calls, each ' +
      'with its bucket, secret filter and fit, and the reason for each arg that skips its target',
  )
  withPolicy.capabilities.slack.policy = JSON.parse(lockedText).capabilities.slack.policy
  delete withPolicy.capabilities.slack.policy.permissions['slack-read'].target.most
  writeFileSync(path, JSON.stringify(withPolicy))
  fails(
    'wire.lock.json: capabilities.slack.policy.permissions: needs to be an object of ' +
      'permissions, each with its tier and its target or null',
  )
  delete withPolicy.capabilities.slack.policy
  writeFileSync(path, JSON.stringify(withPolicy))
  fails('wire.lock.json: capabilities.slack.policy: needs to be an object')

  // The lock's own form and the core's entry are read the same way, and a lock from before the
  // history moved into it is another form.
  const whole = JSON.parse(lockedText)
  delete whole.lockVersion
  writeFileSync(path, JSON.stringify(whole))
  fails('wire.lock.json: lockVersion: needs to be 3, the form of the lock this generator reads')
  whole.lockVersion = 1
  writeFileSync(path, JSON.stringify(whole))
  fails('wire.lock.json: lockVersion: needs to be 3, the form of the lock this generator reads')
  whole.lockVersion = 3
  delete whole.core
  writeFileSync(path, JSON.stringify(whole))
  fails('wire.lock.json: core: needs to be an object')
  whole.core = JSON.parse(lockedText).core
  whole.core.revision = 0
  writeFileSync(path, JSON.stringify(whole))
  fails('wire.lock.json: core.revision: needs to be a whole number from 1')
  whole.core.revision = 1
  whole.core.surface.limits.callBurst = { value: 100, range: [1, 2] }
  writeFileSync(path, JSON.stringify(whole))
  fails(
    'wire.lock.json: core.surface.limits: needs to be an object of limits, each ' +
      '{"value": n}, {"range": [a, b]} or {"seconds": n}',
  )
  whole.core.surface.limits.callBurst = { value: 100 }
  whole.core.surface.buckets.calls.burst = 100
  writeFileSync(path, JSON.stringify(whole))
  fails(
    'wire.lock.json: core.surface.buckets: needs to be an object of buckets, each naming the ' +
      'limits it takes from',
  )
})

// The history is the one record of when each item came, so a lock whose history doesn't give
// every item its entry has a revision from 1 to the entry's, and nothing else, doesn't read.
test('theHistoryHasToMatchTheSurface', () => {
  const fails = (change: (lock: Loose) => void, message: string) => {
    const lock = JSON.parse(lockedText)
    change(lock)
    assert.throws(
      () => readLock(JSON.stringify(lock)),
      (error: unknown) =>
        error instanceof SpecError && error.message === `wire.lock.json: ${message}`,
    )
  }
  fails(lock => {
    delete lock.capabilities.notes.introduced.refusals['note-locked']
  }, 'capabilities.notes.introduced.refusals: has no revision for the refusal note-locked, which ' +
    'the entry has')
  fails(lock => {
    delete lock.capabilities.notes.introduced.args['notes.list']
  }, "capabilities.notes.introduced.args: has no revision for notes.list's arg limit, which the " +
    'entry has')
  fails(lock => {
    lock.capabilities.notes.introduced.calls['notes.gone'] = 1
  }, 'capabilities.notes.introduced.calls: has a revision for the call notes.gone, which the ' +
    "entry doesn't have")
  fails(lock => {
    lock.capabilities.notes.introduced.calls['notes.list'] = 3
  }, 'capabilities.notes.introduced.calls: needs to be an object of revisions from 1 to 2')
  fails(lock => {
    lock.capabilities.slack.introduced.fields.SlackMessage = 1
  }, 'capabilities.slack.introduced.fields: needs to be an object of revisions from 1 to 1, ' +
    "under the name of each item's owner")
  fails(lock => {
    delete lock.capabilities.slack.introduced
  }, 'capabilities.slack.introduced: needs to be an object')
  fails(lock => {
    lock.capabilities.slack.introduced.types = {}
  }, "capabilities.slack.introduced.types: isn't a member the history has")
  // A capability's limits are its policy's, all of them, not only the ones its surface names.
  fails(lock => {
    delete lock.capabilities.notes.introduced.limits.noteRefill
  }, 'capabilities.notes.introduced.limits: has no revision for the limit noteRefill, which the ' +
    'entry has')
  fails(lock => {
    lock.capabilities.notes.introduced.limits.noteGone = 1
  }, 'capabilities.notes.introduced.limits: has a revision for the limit noteGone, which the ' +
    "entry doesn't have")
  fails(lock => {
    delete lock.core.introduced.hostRefusals['bad-call']
  }, "core.introduced.hostRefusals: has no revision for the host's refusal bad-call, which the " +
    'entry has')
})

// The README records the seed the real lock started from, and the lock keeps to it: an entry whose
// fingerprint is still the seed's has the seed's revision, any other has moved past it, and what
// the seed brought at jobs 2 keeps that revision.
test('theRealLockKeepsTheSeed', () => {
  const real = join(import.meta.dirname, '..')
  const readme = readFileSync(join(real, 'README.md'), 'utf8')
  // The digest a base without a lock checks the checkout's lock against is the one recorded here.
  assert.ok(readme.includes(`\`${seedSha256}\``), 'README.md records seedSha256')
  const rows = [...readme.matchAll(/^\| ([a-z][a-z-]*) \| (\d+) \| `([0-9a-f]{64})` \|$/gm)]
  assert.deepEqual(
    rows.map(([, name]) => name),
    ['core', 'storage', 'notify', 'bifrost-data', 'jobs', 'discuss', 'slack', 'links'],
  )
  const lock = readLock(readFileSync(join(real, 'wire.lock.json'), 'utf8'))
  for (const [, name, revision, sha256] of rows) {
    const entry = name === 'core' ? lock.core : lock.capabilities[name]
    assert.ok(entry !== undefined, name)
    if (entry.sha256 === sha256) assert.equal(entry.revision, Number(revision), name)
    else assert.ok(entry.revision > Number(revision), name)
  }
  const jobs = lock.capabilities.jobs.introduced
  assert.deepEqual(
    [
      jobs.limits.dailyCapInAll,
      jobs.limits.dailyCapInAllRange,
      jobs.refusals['bifrost-job-cap-reached'],
    ],
    [2, 2, 2],
  )
})

test('theLockFileReadsBackAndFitsTheRepo', () => {
  assert.deepEqual(Object.keys(JSON.parse(lockedText)), [
    'generatedBy',
    'lockVersion',
    'core',
    'capabilities',
  ])
  assert.deepEqual(readLock(lockedText).capabilities, locked.capabilities)
  assert.deepEqual(readLock(lockedText).core, locked.core)
  for (const line of lockedText.split('\n')) assert.ok(line.length <= 100, line)
})

// A repo folder of its own with the good fixture, and its lock, as its protocol package,
// generated once.
function generated(): { root: string; protocol: string } {
  const root = mkdtempSync(join(scratch, 'repo-'))
  const protocol = join(root, 'modules', 'protocol')
  cpSync(good, protocol, { recursive: true })
  assert.deepEqual(run(protocol, root, false, noDocs).breaches, [])
  return { root, protocol }
}

function snapshot(root: string): Map<string, string> {
  const found = new Map<string, string>()
  const walk = (folder: string) => {
    for (const entry of readdirSync(folder, { withFileTypes: true })) {
      const full = join(folder, entry.name)
      if (entry.isDirectory()) walk(full)
      else found.set(relative(root, full), readFileSync(full, 'utf8'))
    }
  }
  walk(root)
  return found
}

// Changes one spec file in the copy, writing it back as ASCII as a spec has to be.
function edit(protocol: string, name: string, change: (spec: Loose) => void) {
  const path = join(protocol, 'capabilities', `${name}.json`)
  const spec = JSON.parse(readFileSync(path, 'utf8'))
  change(spec)
  writeFileSync(
    path,
    JSON.stringify(spec, null, 2).replace(
      /[\x80-\uffff]/g,
      char => `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`,
    ),
  )
}

// Drops slack.user from the copy's slack.json, with its sample and examples.
function dropSlackUser(spec: Loose) {
  delete spec.calls['slack.user']
  delete spec.samples.demo['slack.user']
  spec.examples = spec.examples.filter((example: { call: string }) => example.call !== 'slack.user')
}

test('checkListsEachBreach', () => {
  const { root, protocol } = generated()
  edit(protocol, 'slack', dropSlackUser)
  edit(protocol, 'notes', spec => {
    spec.limits.noteTitle.value = 60
  })
  const before = snapshot(root)
  const result = run(protocol, root, true, noDocs)
  assert.deepEqual(result.breaches, [
    "capabilities/notes.json: notes.write's arg title takes less than it did (1.9.0 shipped " +
      'notes 2)',
    'capabilities/notes.json: the limit noteTitle went down from 80 to 60 (1.9.0 shipped notes 2)',
    'capabilities/slack.json: the call slack.user is gone (1.9.0 shipped slack 1)',
  ])
  assert.deepEqual(result.stale, [])
  assert.deepEqual(snapshot(root), before)
})

test('plainGenerateWritesNothingOnABreach', () => {
  const { root, protocol } = generated()
  edit(protocol, 'slack', dropSlackUser)
  const before = snapshot(root)
  const result = run(protocol, root, false, noDocs)
  assert.deepEqual(result.breaches, [
    'capabilities/slack.json: the call slack.user is gone (1.9.0 shipped slack 1)',
  ])
  assert.deepEqual(result.written, [])
  assert.deepEqual(snapshot(root), before)
})

// Every file goes through a temporary file beside it that's renamed into place once they're all
// written, so a write that fails partway leaves every file as it was and no temporary file behind.
// Here the testing folder takes no new file, so the run fails after writing the Swift and the
// client's temporary files, where writing each file in place would have changed them already.
test('aPlainRunWritesWholeFilesOrNone', () => {
  const { root, protocol } = generated()
  edit(protocol, 'slack', spec => {
    spec.limits.slackHistory.range = [1, 100]
  })
  const testing = join(root, 'modules', 'framework', 'src', 'testing', 'generated')
  const before = snapshot(root)
  chmodSync(testing, 0o555)
  try {
    assert.throws(() => run(protocol, root, false, noDocs), /EACCES|permission denied/i)
  } finally {
    chmodSync(testing, 0o755)
  }
  assert.deepEqual(snapshot(root), before)

  const written = run(protocol, root, false, noDocs)
  assert.ok(written.written.includes('modules/protocol/wire.lock.json'))
  assert.ok(written.written.some(path => path.endsWith('/testing/generated/slack.ts')))
  assert.ok(![...snapshot(root).keys()].some(path => path.endsWith('.tmp')))
  assert.deepEqual(run(protocol, root, true, noDocs).stale, [])
})

// A rename swaps a whole file in, so a rename that fails after others went through leaves each
// file as it was or as it should be, takes every temporary file away and says how far it got, and
// the next run writes the rest. Here the second file's place is a folder, which no file can be
// renamed onto, once its temporary file is already written.
test('aRenameThatFailsPartwayLeavesEveryFileWhole', () => {
  const root = mkdtempSync(join(scratch, 'renames-'))
  const files = [
    ['out/a.txt', 'new a'],
    ['out/b', 'new b'],
    ['out/c.txt', 'new c'],
  ] as const
  mkdirSync(join(root, 'out', 'b'), { recursive: true })
  writeFileSync(join(root, 'out', 'a.txt'), 'old a')
  writeFileSync(join(root, 'out', 'b', 'kept.txt'), 'kept')
  writeFileSync(join(root, 'out', 'c.txt'), 'old c')
  assert.throws(
    () => writeAll(root, files),
    (error: unknown) =>
      error instanceof OutputError &&
      error.message.startsWith("out/b: couldn't rename it into " + 'place (') &&
      error.message.endsWith(
        '). 1 of 3 files written. Remaining files ' + 'unchanged. Run the generator again.',
      ),
  )
  assert.deepEqual(
    snapshot(root),
    new Map([
      ['out/a.txt', 'new a'],
      ['out/b/kept.txt', 'kept'],
      ['out/c.txt', 'old c'],
    ]),
  )

  rmSync(join(root, 'out', 'b'), { recursive: true })
  writeAll(root, files)
  assert.deepEqual(snapshot(root), new Map(files))
})
