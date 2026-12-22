// Tests what ui.json adds to the specs and the signals any of them can have: the checks on both,
// what a change to them does to its revision and what's refused, the enums that can gain values,
// and how the lock holds them. The good fixture has none of them, so each case gives it the spec it
// needs. Vitest runs this file as it is: pnpm exec vitest run protocol/test/ui.test.ts, from
// modules/.
import assert from 'node:assert/strict'
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { afterAll, describe, test } from 'vitest'

import { loadSpecs, problemLine, SpecError } from '../src/check.ts'
import type { Lock } from '../src/lock.ts'
import { lockText, readEntry, readLock } from '../src/lock.ts'
import { outputs } from '../src/outputs.ts'
import { planLock } from '../src/plan.ts'
import { nothingReleased, releasedByTags } from '../src/released.ts'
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
    widthMost: { value: 10, client: true, doc: ['The most a width can be.'] },
    titleText: { value: 80, client: true, doc: ['The most a title takes.'] },
  },
  blocks: {
    Badge: {
      doc: ['A small label.'],
      props: { tone: { choice: ['neutral', 'accent', 'danger'] }, icon: 'icon' },
      required: [],
      children: 'text',
    },
    Field: {
      doc: ['A field.'],
      props: {
        label: { text: 'shortText' },
        detail: { text: 'longText', lines: true },
        width: { int: [1, 10] },
        title: { line: [1, 'titleText'] },
        choices: { options: [2, 8] },
      },
      required: ['label'],
      children: 'none',
    },
    Source: {
      doc: ['A link.'],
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
const grown = (change: (ui: Loose, slack: Loose) => void) => {
  const specs = specsWith(change)
  const plan = planLock(locked, specs, nothingReleased)
  return { plan, specs, entry: plan.entries.find(each => each.name === 'ui') }
}

test('aNewBlockPropChoiceIconOrSignalKeyTakesTheNextRevision', () => {
  const { plan } = grown(spec => {
    spec.icons.push('plus')
    spec.blocks.Badge.props.tone.choice.push('success')
    spec.blocks.Field.props.hint = { text: 'shortText' }
    spec.blocks.Rule = { doc: ['A line.'], props: {}, required: [], children: 'none' }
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
    ", but ui can't grow once it's shipped until ModuleCompiler checks a module against the " +
    'revision each block, prop and value came in, and a module can ask for a block at a ' +
    'revision. modules/protocol/README.md says what that takes, under "What ui needs before it ' +
    'can grow"'
  const cases: [string, (spec: Loose) => void, string[]][] = [
    [
      'a block',
      spec => {
        spec.blocks.Rule = { doc: ['A line.'], props: {}, required: [], children: 'none' }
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
    const newer = planLock(locked, second, nothingReleased).lock
    const released = releasedByTags([
      ['2.0.0', locked],
      ['2.1.0', newer],
    ])
    assert.deepEqual(planLock(newer, second, released).breaches, [])
    assert.deepEqual(planLock(newer, first, released).breaches, [
      'capabilities/ui.json: the icon plus is gone (2.1.0 shipped ui 2)',
    ])
  })

  // Nothing breaks on a signal it's never heard of, so they needn't wait for the blocks.
  test('aSignalIsntHeldBack', () => {
    const { plan, breaches } = planned(spec => {
      spec.signals.theme = 'string'
      spec.signals.update.connection = { only: true, optional: true }
    })
    assert.equal(breaches, '')
    assert.equal(plan.lock.capabilities.ui.revision, 2)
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
        spec.limits.titleText.value = 79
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
      "a signal's key that's always there now",
      spec => {
        spec.signals.update.chosen = { only: true }
      },
      "the signal update's key chosen is always there now, where an older Bifrost leaves it out",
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
    ['a block with no doc', spec => delete spec.blocks.Badge.doc, 'ui.json: blocks.Badge: '],
    [
      'a doc that would end its comment',
      spec => {
        spec.blocks.Badge.props.icon = { icon: true, doc: ['An icon */ or not.'] }
      },
      'ui.json: blocks.Badge.props.icon.doc',
    ],
    [
      'a cut on what is not for reading',
      spec => {
        spec.blocks.Field.props.width.cut = true
      },
      'ui.json: blocks.Field.props.width.cut',
    ],
    [
      'an end no spec has a limit for',
      spec => {
        spec.blocks.Field.props.width.int = [1, 'tinyWidth']
      },
      'ui.json: blocks.Field.props.width.int[1]',
    ],
    [
      'a line whose end is a number',
      spec => {
        spec.blocks.Field.props.title.line = [1, 80]
      },
      'ui.json: blocks.Field.props.title.line',
    ],
    [
      'a named end below the lowest',
      spec => {
        spec.blocks.Field.props.width.int = [11, 'widthMost']
      },
      'ui.json: blocks.Field.props.width.int',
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
      'what a module does without a signal there is none of',
      spec => {
        spec.signalsWithout = { theme: ['It stays as it was.'] }
      },
      'ui.json: signalsWithout.theme',
    ],
    [
      "what a module does without a key there's none of",
      spec => {
        spec.signalsWithout = { 'update.users': ['It asks for them.'] }
      },
      'ui.json: signalsWithout["update.users"]',
    ],
    [
      'a signal another spec has',
      (_spec, slack) => {
        slack.signals = { refresh: 'null' }
      },
      'signals.refresh',
    ],
    [
      "a doc for a signal that's another spec's",
      (_spec, slack) => {
        slack.signalDocs = { refresh: ['The user pressed Refresh.'] }
      },
      'slack.json: signalDocs.refresh',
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

// What a block or a prop says, which text the renderer cuts and what a handler is given are for the
// module's side alone, and a cap is the same cap by its name or by its number, so none of them is a
// change to the wire.
test('docsCutsAndNamedEndsStayOutOfTheLock', () => {
  const { plan, entry } = planned(spec => {
    const { Badge, Field, Source } = spec.blocks
    Badge.doc = ['Another label.', '', 'On one line.']
    Badge.props.icon = { icon: true, doc: ['Before the text.'] }
    Badge.props.tone.doc = ['What it means.']
    Field.props.label.cut = true
    Field.props.title.cut = true
    Field.props.width = { int: [1, 'widthMost'], doc: ['How wide.'] }
    Source.props.href = { link: true, doc: ['A page.'] }
  })
  assert.deepEqual([entry.from, entry.to, entry.changes, entry.review], [1, 1, [], []])
  assert.equal(lockText(plan.lock), lockText(locked))
  assert.deepEqual(plan.lock.capabilities.ui.surface.blocks?.Field.props.width, { int: [1, 10] })
})

test('aHandlerSaysWhatItGivesAndTheLockOnlyThatItsAHandler', () => {
  const change = (form: unknown) => (spec: Loose) => {
    spec.blocks.Badge.props.onPress = form
  }
  const made = (form: unknown) => planLock(locked, specsWith(change(form)), nothingReleased).lock
  assert.equal(
    made({ handler: 'value', doc: ['Gets the value.'] }).capabilities.ui.sha256,
    made('handler').capabilities.ui.sha256,
  )
  assert.throws(() => specsWith(change({ handler: 'a value' })), SpecError)
})

// A cap another spec has can be an end too, as a DiscussButton's title has discuss.json's.
test('anEndCanBeAnotherSpecsLimit', () => {
  const specs = specsWith((spec, slack) => {
    slack.limits.reach = { value: 12, client: true }
    spec.blocks.Field.props.width.int = [1, 'reach']
  })
  const width = specs.specs.find(each => each.capability === 'ui')?.blocks.Field.props.width
  assert.deepEqual(width?.form, { int: [1, 12], end: 'reach' })
})

describe('whatTheFrameworkGetsForABlock', () => {
  const specs = specsWith(spec => {
    const { Badge, Field, Source } = spec.blocks
    Badge.doc = ['Another label.', '', 'On one line.']
    Badge.props.onPress = { handler: 'value', doc: ['Gets the value.'] }
    Field.props.title.cut = true
    Source.props.href = { link: true, doc: ['A page.'] }
    spec.blocks.Rule = { doc: ['A line.'], props: {}, required: [], children: 'none' }
  })
  const made = outputs(
    specs,
    locked,
    { baselines: { 1: { ui: 1 } }, releases: [] },
    nothingReleased,
  )
  const file = (name: string) => made.get(`modules/framework/src/blocks/generated/${name}.ts`) ?? ''
  const holds = (name: string, ...lines: string[]) => {
    const text = file(name)
    assert.ok(text.includes(lines.join('\n')), text)
  }

  test('aComponentWithItsDocAndProps', () =>
    holds(
      'blocks',
      '/** The props of a `Badge`. */',
      'export interface BadgeProps {',
      "  tone?: 'neutral' | 'accent' | 'danger'",
      '  icon?: IconName',
      '  /** Gets the value. */',
      '  onPress?: (value: string) => void',
      '  children?: TextChildren',
      '}',
      '',
      '/**',
      ' * Another label.',
      ' *',
      ' * On one line.',
      ' */',
      "export const Badge = block<BadgeProps>('Badge')",
    ))

  test('exactlyOneOfTwoProps', () =>
    holds(
      'blocks',
      '/** The props of a `Source`, with either `href` or `slack` and never both. */',
      'export type SourceProps = {',
      '  children?: ReactNode',
      '} & (',
      '  | {',
      '      /** A page. */',
      '      href: string',
      '      slack?: never',
      '    }',
      '  | {',
      '      slack: SlackRef',
      '      href?: never',
      '    }',
      ')',
    ))

  test('aBlockThatTakesAndHoldsNothing', () =>
    holds(
      'blocks',
      '/** A `Rule` has no props. */',
      'export type RuleProps = Record<never, never>',
    ))

  test('itsRules', () => {
    holds(
      'rules',
      "const line1ToTitleTextCut = { kind: 'line', min: 1, limit: 'titleText', " +
        'cut: true } as const',
    )
    holds(
      'rules',
      '  Source: {',
      '    props: { href: link, slack: slackRef },',
      '    required: [],',
      "    exactlyOne: ['href', 'slack'],",
      "    children: 'blocks',",
      '  },',
    )
  })
})

// The Swift takes a named cap from where Heimdall keeps it, so a test that lowers one there lowers
// it in the block's rule too.
describe('whatHeimdallGetsForABlock', () => {
  const specs = specsWith((spec, slack) => {
    slack.limits.reach = { value: 12, client: true }
    spec.blocks.Field.props.width.int = [1, 'reach']
    spec.blocks.Field.props.title.line = [1, 'titleText']
    spec.blocks.Rule = { doc: ['A line.'], props: {}, required: [], children: 'none' }
  })
  const folder = 'Packages/Bifrost/Sources/Heimdall/Model/Capabilities'
  const made = outputs(
    specs,
    locked,
    { baselines: { 1: { ui: 1 } }, releases: [] },
    nothingReleased,
  )
  const text = made.get(`${folder}/Blocks.generated.swift`) ?? ''
  const rows: [string, string[]][] = [
    ['itsKind', ['    case badge = "Badge"']],
    ['aBlockWithNothing', ['        case .rule:', '            BlockSchema([:], children: .none)']],
    ['aCapOfItsOwn', ['"title": .line(1...limits.titleText),']],
    ['aCapOfAnotherSpec', ['"width": .int(1...CallLimits.standard.reach),']],
    [
      'exactlyOneOfTwoProps',
      [
        '                [',
        '                    "href": .link,',
        '                    "slack": .slackRef,',
        '                ],',
        '                exactlyOne: ["href", "slack"], children: .blocks)',
      ],
    ],
    ['theCaps', ['package enum UILimits {']],
    ['theIcons', ['    package static let names: Set<String> = [']],
  ]
  test.each(rows)('%s', (_, lines) => assert.ok(text.includes(lines.join('\n')), text))
})

// The client has a type of what each signal hands a module, with its doc, and rewording one is no
// change to the wire. They're all in one interface whichever spec they come from, as a module hears
// one by its name alone.
describe('theSignalsAModuleHears', () => {
  // The baseline has both capabilities at 1, so anything a case adds came after it.
  const releases = { baselines: { 1: { ui: 1, slack: 1 } }, releases: [] }
  const signalsFile = (specs: Specs, lock: Lock) => {
    const made = outputs(specs, lock, releases, nothingReleased)
    return made.get('modules/framework/src/client/generated/signals.ts') ?? ''
  }
  const holds = (text: string, ...lines: string[]) =>
    assert.ok(text.includes(lines.join('\n')), text)

  test('eachIsTypedWithItsDoc', () => {
    const docs = { refresh: ['The user pressed Refresh.'], update: ['Slack messages were read.'] }
    const { plan, entry } = planned(spec => {
      spec.signalDocs = docs
    })
    assert.deepEqual([entry.from, entry.to, entry.changes, entry.review], [1, 1, [], []])
    const specs = specsWith(spec => {
      spec.signalDocs = docs
    })
    holds(
      signalsFile(specs, plan.lock),
      '/** What each signal hands a module, by its name. */',
      'export interface Signals {',
      '  /** The user pressed Refresh. */',
      '  readonly refresh: null',
      '  readonly focus: string',
      '  readonly panels: string[]',
      '  /** Slack messages were read. */',
      '  readonly update: { readonly slack: string[]; readonly chosen?: true }',
      '}',
    )
  })

  // One more key was once enough to take update's line past the 100 columns the generator allows.
  test('oneTooLongForALineHasAKeyToEach', () => {
    const { plan, specs } = grown(spec => {
      spec.signals.update.connection = { only: true, optional: true }
      spec.signals.update.channelNames = { list: 'string', optional: true }
      spec.signals.update.workspace = 'string'
      spec.signalsWithout = {
        'update.connection': ['Ask again in a while.'],
        'update.channelNames': ['Ask for them.'],
        'update.workspace': ['Leave it out.'],
      }
    })
    // workspace is always there on a Bifrost that has it, and an older one still leaves it out.
    holds(
      signalsFile(specs, plan.lock),
      '  readonly update: {',
      '    readonly slack: string[]',
      '    readonly chosen?: true',
      '    readonly connection?: true',
      '    readonly channelNames?: string[]',
      '    readonly workspace?: string',
      '  }',
    )
  })

  test('anySpecCanSendOne', () => {
    const { plan, specs } = grown((_ui, slack) => {
      slack.signals = { posted: { channel: 'string' } }
      slack.signalDocs = { posted: ['Somebody posted in a channel.'] }
      slack.signalsWithout = { posted: ['Read the channel on a timer.'] }
    })
    assert.deepEqual(plan.breaches, [])
    assert.equal(plan.lock.capabilities.slack.introduced.signals?.posted, 2)
    const text = signalsFile(specs, plan.lock)
    holds(text, '  readonly refresh: null')
    holds(
      text,
      '  /**',
      '   * Somebody posted in a channel.',
      '   *',
      '   * Since slack 2, so an older Bifrost never sends it. Read the channel on a timer.',
      '   */',
      '  readonly posted: { readonly channel: string }',
    )
    assert.equal(text.split('export interface Signals {').length, 2)
  })

  // What came after a release says what a module does without it, or the files aren't written.
  test('aLaterOneSaysWhatAModuleDoesWithoutIt', () => {
    const change = (signalsWithout: Loose) => (spec: Loose) => {
      spec.signals.closing = 'null'
      spec.signals.update.users = { list: 'string' }
      spec.signalsWithout = signalsWithout
    }
    const closing = ['Save as things change.']
    const users = ['Ask for the names it draws.']
    const refusal = (name: string) =>
      `capabilities/ui.json: ${name}\nSay in "signalsWithout" what a module does on a Bifrost ` +
      "that never sends it. If it can't do without, give it a call."
    const { plan, entry } = planned(change({}))
    assert.deepEqual(plan.breaches, [])
    assert.deepEqual([entry.from, entry.to], [1, 2])
    for (const [without, missing] of [
      [{}, 'update.users'],
      [{ closing }, 'update.users'],
      [{ 'update.users': users }, 'closing'],
    ] as const) {
      assert.throws(() => signalsFile(specsWith(change(without)), plan.lock), {
        name: 'Error',
        message: refusal(missing),
      })
    }
    const both = { closing, 'update.users': users }
    holds(
      signalsFile(specsWith(change(both)), plan.lock),
      '  /** Since ui 2, so an older Bifrost never sends users. Ask for the names it draws. */',
      '  readonly update: { readonly slack: string[]; readonly chosen?: true; ' +
        'readonly users?: string[] }',
      '  /** Since ui 2, so an older Bifrost never sends it. Save as things change. */',
      '  readonly closing: null',
    )
    // It's wording, so changing it is no change to the wire.
    const { ui: worded } = planned(change(both)).plan.lock.capabilities
    assert.equal(worded.sha256, plan.lock.capabilities.ui.sha256)
  })

  // A module that's already installed hears a new key on a signal it listens for, so a person has
  // to look at whether it belongs there. Nothing listens for a new signal yet.
  test('aNewKeyNeedsReviewAndANewSignalDoesnt', () => {
    const review = planned(spec => {
      spec.signals.closing = 'null'
      spec.signals.update.users = { list: 'string', optional: true }
    }).entry.review
    assert.deepEqual(review, [
      "the signal update's key users is new, and every module that listens for update hears it, " +
        'so it has to be about the same thing',
    ])
  })

  // The harness reads when each came from the catalogue, and a capability with none has no signals
  // there at all.
  test('theCatalogueSaysWhenEachCame', () => {
    const { plan, specs } = grown(spec => {
      spec.signals.closing = 'null'
      spec.signals.update.users = { list: 'string' }
      spec.signalsWithout = { closing: ['Save sooner.'], 'update.users': ['Ask for them.'] }
    })
    const made = outputs(specs, plan.lock, releases, nothingReleased)
    const { capabilities } = JSON.parse(
      made.get('modules/framework/src/client/generated/catalogue.json') ?? '',
    )
    assert.deepEqual(capabilities.ui.signals, {
      refresh: { since: 1, keys: {} },
      focus: { since: 1, keys: {} },
      panels: { since: 1, keys: {} },
      update: { since: 1, keys: { slack: 1, chosen: 1, users: 2 } },
      closing: { since: 2, keys: {} },
    })
    assert.ok(!Object.hasOwn(capabilities.slack, 'signals'))
  })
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
    const plan = planLock(base(false), withEnum(true), nothingReleased)
    assert.deepEqual(plan.breaches, [])
    const review = plan.entries.find(each => each.name === 'notes')?.review ?? []
    assert.match(review.join('\n'), /is open now, so an answer can give a value/)
  })
})

// No base and no tag has a lock of another form, so one that says so was never written by this.
describe('onlyTodaysFormOfTheLockReads', () => {
  const wanted = /lockVersion: needs to be 3, the form of the lock this generator reads$/
  test.each([2, 4, '3', undefined])('%s', version => {
    const other = { ...JSON.parse(goodLockText), lockVersion: version }
    assert.throws(() => readLock(JSON.stringify(other)), wanted)
    const { slack } = locked.capabilities
    assert.throws(() => readEntry(slack, version as number, 'snapshot.json'), wanted)
  })

  test('anEmptyMemberIsRefused', () => {
    const entry: Loose = structuredClone(locked.capabilities.slack)
    entry.surface.icons = []
    assert.throws(() => readEntry(entry, 3, 'snapshot.json'), /surface\.icons/)
  })
})

test('aSpecWithNoServiceHasOnlyItsBlocksAndTheClient', () => {
  const specs = specsWith()
  const made = outputs(specs, locked, { baselines: {}, releases: [] }, nothingReleased)
  const named = [...made.keys()].filter(path =>
    /\/ui\.ts$|\/U[Ii]\.|\/Blocks\.|\/blocks\//.test(path),
  )
  assert.deepEqual(named.sort(), [
    'Packages/Bifrost/Sources/Heimdall/Model/Capabilities/Blocks.generated.swift',
    'modules/framework/src/blocks/generated/blocks.ts',
    'modules/framework/src/blocks/generated/rules.ts',
    'modules/framework/src/client/generated/ui.ts',
  ])
  const shared =
    made.get('Packages/Bifrost/Sources/Heimdall/Model/Capabilities/Capabilities.generated.swift') ??
    ''
  assert.match(shared, /\[storage, notes, slack, board\]/)
  assert.match(shared, /"ui": Capability\(/)
})
