// Tests what ui.json adds to the specs: the checks on its blocks, icons and signals, what a change
// to them does to its revision and what's refused, the enums that can gain values, and form 3 of
// the lock, which holds them, beside form 2, which doesn't. The good fixture has none of them, so
// each case gives it the spec it needs. Vitest runs this file as it is: pnpm exec vitest run
// protocol/test/ui.test.ts, from modules/.
import assert from 'node:assert/strict'
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterAll, describe, test } from 'vitest'

import { loadSpecs, problemLine, SpecError } from '../src/check.ts'
import type { Lock } from '../src/lock.ts'
import { contractSha, lockText, readEntry, readLock } from '../src/lock.ts'
import { outputs } from '../src/outputs.ts'
import { planLock } from '../src/plan.ts'
import { releasedByTags } from '../src/released.ts'
import type { Specs } from '../src/spec.ts'
import { planShipped } from './shipped.ts'

// biome-ignore lint/suspicious/noExplicitAny: a case changes a spec into shapes its type rules out
type Loose = any

const good = join(import.meta.dirname, 'fixtures', 'good')
const scratch = mkdtempSync(join(tmpdir(), 'bifrost-protocol-ui-'))
afterAll(() => rmSync(scratch, { recursive: true, force: true }))

const goodLockText = readFileSync(join(good, 'wire.lock.json'), 'utf8')

const ui = () => ({
  capability: 'ui',
  title: 'Blocks',
  doc: ['The blocks a module draws with.'],
  icons: ['check', 'copy'],
  limits: {
    nodes: { value: 50, client: true, doc: ['The nodes in a tree.'] },
    shortText: { value: 200, client: true, doc: ['The most a label takes.'] },
    longText: { value: 8000, client: true, doc: ['The most a detail takes.'] },
  },
  blocks: {
    Badge: {
      props: { tone: { choice: ['neutral', 'accent', 'danger'] }, icon: 'icon' },
      required: [],
      children: 'text',
    },
    Field: {
      props: {
        label: { text: 'shortText' },
        detail: { text: 'longText', lines: true },
        width: { int: [1, 10] },
        title: { line: [1, 80] },
        choices: { options: [2, 8] },
      },
      required: ['label'],
      children: 'none',
    },
    Source: {
      props: { href: 'link', slack: 'slackRef' },
      required: [],
      exactlyOne: ['href', 'slack'],
      children: 'blocks',
    },
  },
  signals: {
    refresh: 'null',
    focus: 'string',
    panels: { list: 'string' },
    update: { slack: { list: 'string' }, chosen: { only: true, optional: true } },
  },
})

// The good fixture with the spec above in it, or as change leaves it, from a folder of its own.
function specsWith(change: (ui: Loose, slack: Loose) => void = () => {}): Specs {
  const root = mkdtempSync(join(scratch, 'specs-'))
  cpSync(good, root, { recursive: true })
  const read = (path: string) => JSON.parse(readFileSync(join(root, path), 'utf8'))
  // A spec holds anything outside ASCII as an escape, so what's written back does too.
  const write = (path: string, value: unknown) =>
    writeFileSync(
      join(root, path),
      JSON.stringify(value, null, 2).replace(
        /[\x80-\uffff]/g,
        char => `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`,
      ),
    )
  const core = read('core.json')
  core.capabilities.push('ui')
  const spec = ui()
  const slack = read('capabilities/slack.json')
  change(spec, slack)
  write('core.json', core)
  write('capabilities/ui.json', spec)
  write('capabilities/slack.json', slack)
  return loadSpecs(root)
}

const locked: Lock = readLock(lockText(planShipped(readLock(goodLockText), specsWith()).lock))

const planned = (change: (ui: Loose) => void) => {
  const plan = planShipped(locked, specsWith(change))
  const entry = plan.entries.find(each => each.name === 'ui')
  assert.ok(entry)
  return { plan, entry, breaches: plan.breaches.join('\n') }
}

function refused(change: (ui: Loose) => void, line: string) {
  const { breaches } = planned(change)
  assert.ok(breaches.includes(line), `${line}\nisn't in\n${breaches}`)
}

// No release has shipped the blocks yet, so they can still grow.
const grown = (change: (ui: Loose) => void) => {
  const plan = planLock(locked, specsWith(change))
  return { plan, entry: plan.entries.find(each => each.name === 'ui') }
}

test('aNewBlockPropChoiceIconOrSignalKeyTakesTheNextRevision', () => {
  const { plan } = grown(spec => {
    spec.icons.push('plus')
    spec.blocks.Badge.props.tone.choice.push('success')
    spec.blocks.Field.props.hint = { text: 'shortText' }
    spec.blocks.Rule = { props: {}, required: [], children: 'none' }
    spec.signals.update.connection = { only: true, optional: true }
    spec.signals.theme = 'string'
  })
  assert.deepEqual(plan.breaches, [])
  const { revision, introduced } = plan.lock.capabilities.ui
  assert.equal(revision, 2)
  assert.deepEqual(introduced.icons, { check: 1, copy: 1, plus: 2 })
  assert.deepEqual(introduced.choices, {
    'Badge.tone': { neutral: 1, accent: 1, danger: 1, success: 2 },
  })
  assert.equal(introduced.props?.Field.hint, 2)
  assert.equal(introduced.props?.Field.label, 1)
  assert.deepEqual(introduced.blocks, { Badge: 1, Field: 1, Source: 1, Rule: 2 })
  assert.deepEqual(introduced.signalKeys, { update: { slack: 1, chosen: 1, connection: 2 } })
  assert.equal(introduced.signals?.theme, 2)
})

test('aPropThatTakesMoreTakesTheNextRevision', () => {
  const { plan, entry } = grown(spec => {
    spec.blocks.Field.props.width.int = [0, 20]
    spec.blocks.Field.props.label.lines = true
    spec.blocks.Field.required = []
    delete spec.blocks.Source.exactlyOne
    spec.blocks.Field.children = 'text'
    spec.limits.longText.value = 9000
  })
  assert.deepEqual(plan.breaches, [])
  assert.equal(plan.lock.capabilities.ui.revision, 2)
  const text = entry?.changes.join('\n') ?? ''
  assert.match(text, /Field's prop width takes more than it did/)
  assert.match(text, /Field's prop label takes more than it did/)
})

// A module's build can't tell yet which Bifrosts have a block, so once a release has them nothing
// can be added to the blocks or widened, whatever a module could make of it.
describe('uiCantGrowUntilTheCompilerKnows', () => {
  const why =
    ", but ui can't grow once it's shipped until a build can tell which Bifrosts have what's new"
  const cases: [string, (spec: Loose) => void, string[]][] = [
    [
      'a block',
      spec => {
        spec.blocks.Rule = { props: {}, required: [], children: 'none' }
      },
      ['the block Rule is new'],
    ],
    [
      'a prop and a choice',
      spec => {
        spec.blocks.Field.props.hint = { text: 'shortText' }
        spec.blocks.Badge.props.tone.choice.push('success')
      },
      ["Field's prop hint is new", "Badge.tone's choice success is new"],
    ],
    ['an icon', spec => spec.icons.push('plus'), ['the icon plus is new']],
    [
      'a signal and a key',
      spec => {
        spec.signals.theme = 'string'
        spec.signals.update.connection = { only: true, optional: true }
      },
      ['the signal theme is new', "the signal update's key connection is new"],
    ],
    [
      'a prop that takes more',
      spec => {
        spec.blocks.Field.props.width.int = [0, 20]
      },
      ["Field's prop width takes more than it did"],
    ],
    [
      'a limit that went up',
      spec => {
        spec.limits.nodes.value = 51
      },
      ['nodes increased from 50 to 51'],
    ],
    [
      'a prop that can be left out now',
      spec => {
        spec.blocks.Field.required = []
      },
      ['Field allows more than it did'],
    ],
    [
      'children it had none of',
      spec => {
        spec.blocks.Field.children = 'text'
      },
      ['Field allows more than it did'],
    ],
    [
      'neither of two needed now',
      spec => {
        delete spec.blocks.Source.exactlyOne
      },
      ['Source allows more than it did'],
    ],
    [
      "a key that's always there now",
      spec => {
        spec.signals.update.chosen = { only: true }
      },
      ["the signal update's key chosen is always there now"],
    ],
  ]
  test.each(cases)('%s', (_name, change, lines) => {
    assert.deepEqual(
      planned(change).plan.breaches.sort(),
      lines.map(line => `capabilities/ui.json: ${line}${why}`).sort(),
    )
    assert.deepEqual(grown(change).plan.breaches, [])
  })

  // What goes is only refused for going.
  test('aLimitThatGoesDownIsntGrowth', () => {
    assert.deepEqual(planned(spec => (spec.limits.nodes.value = 49)).plan.breaches, [
      'capabilities/ui.json: the limit nodes went down from 50 to 49',
    ])
  })

  test('onlyWhatTheNewestReleaseHasntGotIsNew', () => {
    const first = specsWith()
    const second = specsWith(spec => spec.icons.push('plus'))
    const newer = planLock(locked, second).lock
    const released = releasedByTags([
      ['2.0.0', locked],
      ['2.1.0', newer],
    ])
    assert.deepEqual(planLock(newer, second, released).breaches, [])
    assert.deepEqual(planLock(newer, first, released).breaches, [
      'capabilities/ui.json: the icon plus is gone (2.1.0 shipped ui 2)',
    ])
  })

  test('nothingElseIsHeldBack', () => {
    const { plan } = planned(() => {})
    assert.deepEqual(plan.breaches, [])
    const specs = specsWith((_ui, slack) => {
      slack.calls['slack.user'].args.full = { type: 'bool', optional: true }
      slack.calls['slack.user'].client = 'user(id, { full })'
    })
    assert.deepEqual(planShipped(locked, specs).breaches, [])
  })
})

test('anOrderOrAWordingOfTheBlocksLeavesTheRevision', () => {
  const { plan } = planned(spec => {
    spec.icons.reverse()
    spec.blocks.Badge.props.tone.choice.reverse()
    spec.blocks.Source.exactlyOne.reverse()
    spec.doc = ['Said another way.']
  })
  assert.equal(plan.lock.capabilities.ui.revision, 1)
})

test('aBlockThatLosesAChoiceIsRefused', () => {
  refused(spec => {
    spec.blocks.Badge.props.tone.choice.pop()
  }, "Badge's prop tone lost the choice danger")
})

test('aSignalThatLosesAKeyIsRefused', () => {
  refused(spec => {
    delete spec.signals.update.slack
  }, "the signal update's key slack is gone")
})

describe('aBlockAnIconOrASignalThatGivesLessIsRefused', () => {
  const cases: [string, (spec: Loose) => void, string][] = [
    ['a block', spec => delete spec.blocks.Badge, 'the block Badge is gone'],
    ['a prop', spec => delete spec.blocks.Badge.props.icon, "Badge's prop icon is gone"],
    [
      'a prop of another type',
      spec => {
        spec.blocks.Badge.props.icon = 'bool'
      },
      "Badge's prop icon has another type now",
    ],
    [
      'a range',
      spec => {
        spec.blocks.Field.props.width.int = [2, 10]
      },
      "Field's prop width takes less than it did",
    ],
    [
      'a line',
      spec => {
        spec.blocks.Field.props.title.line = [1, 79]
      },
      "Field's prop title takes less than it did",
    ],
    [
      'the options',
      spec => {
        spec.blocks.Field.props.choices.options = [2, 7]
      },
      "Field's prop choices takes less than it did",
    ],
    [
      'the lines',
      spec => {
        delete spec.blocks.Field.props.detail.lines
      },
      "Field's prop detail takes less than it did",
    ],
    [
      "a text's limit",
      spec => {
        spec.limits.shortText.value = 199
      },
      "Field's prop label takes less than it did",
    ],
    [
      'a smaller limit by another name',
      spec => {
        spec.blocks.Field.props.detail.text = 'shortText'
      },
      "Field's prop detail takes less than it did",
    ],
    [
      'a prop needed now',
      spec => {
        spec.blocks.Field.required.push('width')
      },
      "Field's prop width is needed now",
    ],
    [
      'one of two needed now',
      spec => {
        spec.blocks.Field.exactlyOne = ['width', 'title']
      },
      'Field needs exactly one of width or title now',
    ],
    [
      'other children',
      spec => {
        spec.blocks.Badge.children = 'blocks'
      },
      'Badge held text and holds blocks now',
    ],
    ['an icon', spec => spec.icons.pop(), 'the icon copy is gone'],
    ['a signal', spec => delete spec.signals.focus, 'the signal focus is gone'],
    [
      'a signal of another value',
      spec => {
        spec.signals.focus = 'null'
      },
      'the signal focus has another value now',
    ],
    [
      'a key that can be left out now',
      spec => {
        spec.signals.update.slack.optional = true
      },
      "the signal update's key slack can be left out now",
    ],
    [
      'a key of another type',
      spec => {
        spec.signals.update.slack = 'string'
      },
      "the signal update's key slack has another type now",
    ],
    [
      'a limit no prop names',
      spec => {
        spec.limits.nodes.value = 49
      },
      'the limit nodes went down from 50 to 49',
    ],
  ]
  test.each(cases)('%s', (_name, change, line) => refused(change, line))
})

describe('aBadUISpecIsRefused', () => {
  const cases: [string, (spec: Loose, slack: Loose) => void, string][] = [
    [
      'blocks in another spec',
      (_spec, slack) => {
        slack.blocks = {}
      },
      'slack.json: blocks',
    ],
    [
      'a prop kind no block has',
      spec => {
        spec.blocks.Badge.props.icon = 'picture'
      },
      'ui.json: blocks.Badge.props.icon',
    ],
    [
      'a limit the spec has not got',
      spec => {
        spec.blocks.Field.props.label.text = 'tinyText'
      },
      'ui.json: blocks.Field.props.label.text',
    ],
    [
      'a range the wrong way round',
      spec => {
        spec.blocks.Field.props.width.int = [9, 1]
      },
      'ui.json: blocks.Field.props.width.int',
    ],
    [
      'a required prop the block has not got',
      spec => {
        spec.blocks.Field.required = ['colour']
      },
      'ui.json: blocks.Field.required[0]',
    ],
    [
      'exactly one of one',
      spec => {
        spec.blocks.Source.exactlyOne = ['href']
      },
      'ui.json: blocks.Source.exactlyOne',
    ],
    [
      'children of another kind',
      spec => {
        spec.blocks.Badge.children = 'images'
      },
      'ui.json: blocks.Badge.children',
    ],
    [
      'a doc for a signal there is none of',
      spec => {
        spec.signalDocs = { theme: ['The theme changed.'] }
      },
      'ui.json: signalDocs.theme',
    ],
    ['an icon twice', spec => spec.icons.push('copy'), 'ui.json: icons'],
    [
      'a signal of another value',
      spec => {
        spec.signals.focus = 'number'
      },
      'ui.json: signals.focus',
    ],
    [
      'an open enum in an arg',
      (_spec, slack) => {
        slack.enums = { Sort: { values: ['new'], open: true } }
        slack.calls['slack.history'].args.sort = { type: 'Sort', optional: true }
      },
      'is open, so it can only be in what Bifrost answers',
    ],
    [
      'an enum that says it is not open',
      (_spec, slack) => {
        slack.enums = { Sort: { values: ['new'], open: false } }
      },
      'slack.json: enums.Sort.open',
    ],
  ]
  test.each(cases)('%s', (_name, change, line) => {
    assert.throws(
      () => specsWith(change),
      (error: unknown) => {
        assert.ok(error instanceof SpecError)
        const lines = error.problems.map(problemLine).join('\n')
        assert.ok(lines.includes(line), lines)
        return true
      },
    )
  })
})

// The client has a type of what each signal hands a module, with its doc, and rewording one is no
// change to the wire.
test('eachSignalIsTypedWithItsDoc', () => {
  const docs = { refresh: ['The user pressed Refresh.'], update: ['Slack messages were read.'] }
  const { plan, entry } = planned(spec => {
    spec.signalDocs = docs
  })
  assert.deepEqual([entry.from, entry.to, entry.changes, entry.review], [1, 1, [], []])
  const specs = specsWith(spec => {
    spec.signalDocs = docs
  })
  const releases = { baselines: { 1: {} }, releases: [] }
  const text = outputs(specs, plan.lock, releases).get(
    'modules/framework/src/client/generated/ui.ts',
  )
  assert.ok(
    text?.includes(
      [
        '/** What each signal hands a module, by its name. */',
        'export interface Signals {',
        '  /** The user pressed Refresh. */',
        '  readonly refresh: null',
        '  readonly focus: string',
        '  readonly panels: string[]',
        '  /** Slack messages were read. */',
        '  readonly update: { readonly slack: string[]; readonly chosen?: true }',
        '}',
      ].join('\n'),
    ),
    text,
  )
})

// notes.json's one enum an answer gives, open or closed, with one more value or without.
describe('anOpenEnumGrowsAndAClosedOneDoesnt', () => {
  const withEnum = (open: boolean, extra: string[] = []): Specs => {
    const specs = structuredClone(loadSpecs(good))
    const notes = specs.specs.find(each => each.capability === 'notes')
    assert.ok(notes)
    const [name] = Object.keys(notes.enums)
    notes.enums[name].push(...extra)
    if (open) notes.openEnums = [name]
    return specs
  }
  const base = (open: boolean) =>
    readLock(lockText(planShipped(readLock(goodLockText), withEnum(open)).lock))
  test('open', () => {
    const plan = planShipped(base(true), withEnum(true, ['snoozed']))
    assert.deepEqual(plan.breaches, [])
    const before = base(true).capabilities.notes.revision
    assert.equal(plan.lock.capabilities.notes.revision, before + 1)
  })
  test('closed', () => {
    const plan = planShipped(base(false), withEnum(false, ['snoozed']))
    assert.match(plan.breaches.join('\n'), /gained the value snoozed/)
  })
  test('openThenClosedIsRefused', () => {
    assert.match(
      planShipped(base(true), withEnum(false)).breaches.join('\n'),
      /was open and is closed now/,
    )
  })
  // A module that shipped against the closed one knew every value it could meet, and before a
  // release has it nobody did.
  test('closedThenOpenIsRefusedOnceItShipped', () => {
    assert.match(
      planShipped(base(false), withEnum(true)).breaches.join('\n'),
      /NoteState is open now, so an answer can give a value/,
    )
  })
  test('closedThenOpenIsForReview', () => {
    const plan = planLock(base(false), withEnum(true))
    assert.deepEqual(plan.breaches, [])
    const review = plan.entries.find(each => each.name === 'notes')?.review ?? []
    assert.match(review.join('\n'), /is open now, so an answer can give a value/)
  })
})

describe('formTwoLocksAndSnapshotsStillRead', () => {
  // The fixture's lock as form 2 had it, which didn't say which limits a module gets, so each entry
  // had another fingerprint.
  const older = JSON.parse(goodLockText)
  older.lockVersion = 2
  for (const entry of Object.values<Loose>(older.capabilities)) {
    entry.sha256 = contractSha(entry, 2)
    for (const limit of Object.values<Loose>(entry.policy.limits)) delete limit.client
  }
  const two = JSON.stringify(older)

  test('aLock', () => {
    const old = readLock(two)
    // It says it's form 2, as that's what tells the plan it couldn't have the marks.
    assert.equal(old.lockVersion, 2)
    // An entry nothing has touched keeps its revision and history, on a base and as a snapshot, and
    // is written as form 3 has it, marks and all.
    const plan = planShipped(old, loadSpecs(good))
    assert.deepEqual(plan.breaches, [])
    assert.equal(lockText(plan.lock), goodLockText)
    // In form 3 the marks count, so gaining the same ones there takes a revision.
    const unmarked = planLock({ ...old, lockVersion: 3 }, loadSpecs(good)).lock.capabilities
    assert.equal(unmarked.slack.revision, old.capabilities.slack.revision + 1)
  })

  test('anEntryOnItsOwn', () => {
    const { slack } = JSON.parse(two).capabilities
    assert.deepEqual(readEntry(slack, 2, 'snapshot.json'), slack)
    assert.throws(() => readEntry(slack, 1, 'snapshot.json'), /snapshot\.json: lockVersion/)
  })

  test('formTwoHasNoBlocks', () => {
    assert.throws(
      () => readEntry(locked.capabilities.ui, 2, 'snapshot.json'),
      /isn't a member form 2 has/,
    )
  })

  test('anEmptyMemberIsRefused', () => {
    const entry: Loose = structuredClone(locked.capabilities.slack)
    entry.surface.icons = []
    assert.throws(() => readEntry(entry, 3, 'snapshot.json'), /surface\.icons/)
  })
})

test('aSpecWithNoServiceHasOnlyWhatTheClientAndTheTestsRead', () => {
  const specs = specsWith()
  const made = outputs(specs, locked, { baselines: {}, releases: [] })
  const named = [...made.keys()].filter(path => /\/ui\.ts$|\/UI\.|\/Ui\./.test(path))
  assert.deepEqual(named.sort(), [
    'Packages/Bifrost/Tests/HeimdallTests/Model/UI.generated.swift',
    'modules/framework/src/client/generated/ui.ts',
  ])
  const shared =
    made.get('Packages/Bifrost/Sources/Heimdall/Model/Capabilities/Capabilities.generated.swift') ??
    ''
  assert.match(shared, /\[storage, notes, slack, board\]/)
  assert.match(shared, /"ui": Capability\(/)
})
